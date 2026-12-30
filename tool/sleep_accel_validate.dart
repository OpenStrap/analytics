// VALIDATION HARNESS: score the shipped stager's WAKE decision against
// polysomnography, from raw signals.
//
// sleep-accel (Walch 2019, PhysioNet, doi 10.13026/hmhs-py35, ODC-By 1.0):
// 31 subjects, one lab night each, Apple Watch acceleration and heart rate
// with expert-scored PSG. Open access, NOT committed. Download and unpack:
//   https://physionet.org/content/sleep-accel/1.0.0/
//
// Unlike stager_harness.dart, which scores the decision layer on another
// dataset's features, this runs `cardioStager` itself on 1 Hz input.
//
// WAKE AGAINST SLEEP ONLY. The dataset has no beat-to-beat intervals, so the
// REM and deep scores have no input here and nothing is said about them.
// An Apple Watch is not a WHOOP either: a better number here is a reason to
// check real band nights, not proof on them.
//
// Nothing is filled in. A second with no heart rate stays 0 (the stager's own
// "no reading"), and an epoch missing any second of acceleration is dropped,
// with the recording split there as edge does for an unrecorded gap.
//
// Usage:
//   dart run tool/sleep_accel_validate.dart <unpacked dir> [flags]
//
//   --dev | --holdout  one half of the subject split stager_harness.dart uses.
//                      Choose on dev, report holdout.
//   --full             score the whole recording. Default: first to last sleep
//                      epoch, since production stages an already found window.
//   --sample           use the first acceleration sample of each second rather
//                      than the second's mean.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';

import 'stager_harness.dart' show isHoldoutSubject;

const _epochSec = 30;

/// One subject on the stager's grid: 30 samples per entry of [wake].
class Night {
  final String id;
  final List<double> hr; // 0 = no reading that second
  final List<AccelSample> accel;
  final List<int> runStarts;
  final List<bool> wake; // PSG

  Night(this.id, this.hr, this.accel, this.runStarts, this.wake);
}

/// Pooled wake-against-sleep counts, in epochs.
class WakeScore {
  int hit = 0, missed = 0, falseWake = 0, sleep = 0;

  void add(List<bool> truth, List<bool> called) {
    for (var i = 0; i < truth.length; i++) {
      if (truth[i]) {
        called[i] ? hit++ : missed++;
      } else {
        called[i] ? falseWake++ : sleep++;
      }
    }
  }

  int get n => hit + missed + falseWake + sleep;
  double get sensitivity => hit / (hit + missed);
  double get falseWakeRate => falseWake / (falseWake + sleep);
  double get ppv => hit / (hit + falseWake);
  double get kappa {
    final chance = ((hit + missed) * (hit + falseWake) +
            (falseWake + sleep) * (missed + sleep)) /
        n;
    return (hit + sleep - chance) / (n - chance);
  }
}

/// Reads one subject, or null when no epoch has both a label and complete
/// acceleration. [firstSample] picks the first sample of a second, not its mean.
Future<Night?> loadNight(String root, String id,
    {bool full = false, bool firstSample = false}) async {
  final labels = <int, int>{}; // epoch -> PSG stage
  await for (final v in _rows('$root/labels/${id}_labeled_sleep.txt')) {
    // Anything but wake (0), N1-N3 (1-3, 4 in older scoring) or REM (5) is
    // an unscored epoch.
    if (v[1] >= 0 && v[1] <= 5) labels[v[0] ~/ _epochSec] = v[1].toInt();
  }
  if (labels.isEmpty) return null;
  final asleep = [
    for (final e in labels.entries)
      if (e.value != 0) e.key
  ];
  if (asleep.isEmpty) return null;
  final keep = full ? labels.keys : asleep;
  final first = keep.reduce(math.min), last = keep.reduce(math.max);
  final from = first * _epochSec, to = (last + 1) * _epochSec;

  final sum = List.generate(to - from, (_) => [0.0, 0.0, 0.0]);
  final count = List.filled(to - from, 0);
  await for (final v in _rows('$root/motion/${id}_acceleration.txt')) {
    if (v[0] < from || v[0] >= to) continue;
    final s = v[0].floor() - from;
    if (firstSample && count[s] > 0) continue;
    count[s]++;
    for (var k = 0; k < 3; k++) {
      sum[s][k] += v[k + 1];
    }
  }
  final hrBySec = List.filled(to - from, 0.0);
  await for (final v in _rows('$root/heart_rate/${id}_heartrate.txt')) {
    if (v[0] >= from && v[0] < to) hrBySec[v[0].floor() - from] = v[1];
  }

  final hr = <double>[], accel = <AccelSample>[];
  final runStarts = <int>[], wake = <bool>[];
  var prev = -1;
  for (var e = first; e <= last; e++) {
    final s0 = e * _epochSec - from;
    final label = labels[e];
    if (label == null ||
        count.sublist(s0, s0 + _epochSec).any((c) => c == 0)) {
      continue;
    }
    if (prev >= 0 && e != prev + 1) runStarts.add(hr.length);
    prev = e;
    wake.add(label == 0);
    for (var s = s0; s < s0 + _epochSec; s++) {
      hr.add(hrBySec[s]);
      accel.add(AccelSample((from + s) * 1000.0, sum[s][0] / count[s],
          sum[s][1] / count[s], sum[s][2] / count[s]));
    }
  }
  return wake.isEmpty ? null : Night(id, hr, accel, runStarts, wake);
}

/// Numeric columns of a space- or comma-separated file.
Stream<List<double>> _rows(String path) async* {
  // Latin-1: the files are ASCII, and it skips UTF-8 validation on ~70 MB each.
  final lines =
      File(path).openRead().transform(latin1.decoder).transform(const LineSplitter());
  await for (final line in lines) {
    if (line.trim().isEmpty) continue;
    yield line.trim().split(_sep).map(double.parse).toList(growable: false);
  }
}

final _sep = RegExp('[ ,]+');

/// The shipped stager's wake calls, one per epoch, or null when it abstained.
List<bool>? stagedWake(Night n) {
  final stages =
      cardioStager(n.hr, n.accel, runStarts: n.runStarts).base.stages;
  return stages.isEmpty ? null : [for (final s in stages) s == SleepStage.wake];
}

/// Every subject under [root], read a few at a time (each file is ~70 MB).
Future<List<Night>> loadAll(String root,
    {bool full = false, bool firstSample = false}) async {
  const suffix = '_labeled_sleep.txt';
  final ids = [
    for (final f in Directory('$root/labels').listSync())
      if (f.path.endsWith(suffix))
        f.uri.pathSegments.last.replaceAll(suffix, '')
  ]..sort();
  final nights = <Night>[];
  const parallel = 6;
  for (var i = 0; i < ids.length; i += parallel) {
    final batch = await Future.wait([
      for (final id in ids.skip(i).take(parallel))
        Isolate.run(
            () => loadNight(root, id, full: full, firstSample: firstSample))
    ]);
    nights.addAll(batch.whereType<Night>());
  }
  return nights;
}

Future<void> main(List<String> args) async {
  final root = args.where((a) => !a.startsWith('--')).firstOrNull;
  if (root == null || !Directory('$root/labels').existsSync()) {
    stderr.writeln('usage: dart run tool/sleep_accel_validate.dart '
        '<unpacked sleep-accel dir> [--dev|--holdout] [--full] [--sample]');
    exitCode = 64;
    return;
  }
  var nights = await loadAll(root,
      full: args.contains('--full'), firstSample: args.contains('--sample'));
  if (args.contains('--dev') || args.contains('--holdout')) {
    final want = args.contains('--holdout');
    nights = [
      for (final n in nights)
        if (isHoldoutSubject(n.id) == want) n
    ];
  }
  stdout.writeln('${nights.length} subjects');
  if (nights.isEmpty) {
    exitCode = 1;
    return;
  }
  report('shipped', nights);
  cardioWakeNeedsMotion = false;
  report('no movement needed', nights);
  cardioWakeNeedsMotion = true;
  cardioBridgeShortWake = false;
  report('no short-wake bridge', nights);
  cardioBridgeShortWake = true;
}

/// Prints pooled wake metrics plus the spread over subjects.
void report(String name, List<Night> nights) {
  final all = WakeScore();
  final kappas = <double>[], wakeError = <double>[], absError = <double>[];
  var abstained = 0;
  for (final n in nights) {
    final called = stagedWake(n);
    if (called == null) {
      abstained++;
      continue;
    }
    all.add(n.wake, called);
    final one = WakeScore()..add(n.wake, called);
    if (one.kappa.isFinite) kappas.add(one.kappa);
    wakeError.add((one.falseWake - one.missed) * _epochSec / 60);
    absError.add(wakeError.last.abs());
  }
  String pct(double v) => '${(100 * v).toStringAsFixed(1).padLeft(5)}%';
  stdout.writeln('${name.padRight(20)} wake sens ${pct(all.sensitivity)}  '
      'PPV ${pct(all.ppv)}  sleep called wake ${pct(all.falseWakeRate)}  '
      'kappa ${all.kappa.toStringAsFixed(3)}  '
      'per-subject median kappa ${median(kappas)?.toStringAsFixed(3)}  '
      'wake minutes off, median ${median(wakeError)?.toStringAsFixed(1)} '
      '(absolute ${median(absError)?.toStringAsFixed(1)})'
      '${abstained > 0 ? '  (abstained on $abstained)' : ''}');
}
