import 'dart:math' as math;
import 'dart:typed_data';

import 'package:openstrap_analytics/onehz.dart';
import 'package:openstrap_analytics/src/onehz/sleep/sleep_stages_v2.dart'
    show rebuildBeatTimes;
import 'package:test/test.dart';

const _t0 = 1700000000;

/// A made-up night of [min] minutes. Calm stretches: slow even heart, breathing
/// plain in the beats and the wrist. Busy stretches: a faster, wandering heart.
({
  List<int> ts,
  List<double> hr,
  List<double> ax,
  List<double> ay,
  List<double> az,
  List<double> rr,
  List<double> rrTs,
}) _night(int min, {required bool Function(int minute) busy}) {
  final rnd = math.Random(7);
  final n = min * 60;
  final rr = <double>[], rrTs = <double>[];
  final hr = List<double>.filled(n, 0);
  var t = 0.0, drift = 0.0;
  while (true) {
    final b = busy(t ~/ 60);
    drift = .97 * drift + (rnd.nextDouble() - .5) * (b ? 14 : .6);
    final breath = math.sin(2 * math.pi * (b ? .27 : .22) * t);
    final v = (b ? 900 : 1080) + drift * 3 + breath * (b ? 8 : 35);
    t += v / 1000;
    if (t >= n) break;
    rr.add(v.roundToDouble());
    rrTs.add((_t0 + t) * 1000);
    hr[t.toInt()] = 60000 / v;
  }
  for (var i = 1; i < n; i++) {
    if (hr[i] == 0) hr[i] = hr[i - 1];
  }
  return (
    ts: [for (var i = 0; i < n; i++) _t0 + i],
    hr: hr,
    ax: [for (var i = 0; i < n; i++) .2 + .004 * math.sin(2 * math.pi * .22 * i)],
    ay: List.filled(n, .1),
    az: List.filled(n, .97),
    rr: rr,
    rrTs: rrTs,
  );
}

List<String>? _run(
        ({
          List<int> ts,
          List<double> hr,
          List<double> ax,
          List<double> ay,
          List<double> az,
          List<double> rr,
          List<double> rrTs,
        }) d,
        List<String> labels) =>
    sleepStagesV2(
        labels: labels,
        onsetSec: _t0,
        tsSec: d.ts,
        hr: d.hr,
        ax: d.ax,
        ay: d.ay,
        az: d.az,
        rrMs: d.rr,
        rrTsMs: d.rrTs);

void main() {
  const min = 420;
  // First cycle calm, last stretch of each later cycle busy.
  bool busy(int m) => m > 90 && m % 90 >= 60;
  final d = _night(min, busy: busy);
  final labels = [
    for (var i = 0; i < min * 60 + 17; i++)
      i < 400 || (i > 9000 && i < 9050)
          ? 'wake'
          : i >= 15000 && i < 15100
              ? 'unobserved'
              : 'light'
  ];

  test('wake and unobserved seconds never move, sleep only gets sleep stages',
      () {
    final out = _run(d, labels)!;
    expect(out, hasLength(labels.length));
    for (var i = 0; i < labels.length; i++) {
      if (labels[i] == 'light') {
        expect(out[i], isIn(['light', 'deep', 'rem']));
      } else {
        expect(out[i], labels[i]);
      }
    }
  });

  test('deep lands in the calm first cycle, REM in the later busy stretches',
      () {
    final out = _run(d, labels)!;
    int count(String s, bool Function(int m) where) => [
          for (var i = 0; i < min * 60; i++)
            if (out[i] == s && where(i ~/ 60)) i
        ].length;
    expect(count('deep', (m) => m < 90), greaterThan(count('deep', busy)));
    expect(count('rem', busy), greaterThan(count('rem', (m) => !busy(m))));
    expect(count('deep', (_) => true), greaterThan(0));
    expect(count('rem', (_) => true), greaterThan(0));
  });

  test('the incoming sleep stages do not matter, only asleep or not', () {
    expect(
        _run(d, [for (final l in labels) l == 'light' ? 'rem' : l]),
        _run(d, labels));
  });

  test('too few beats, a short night and a night awake keep the old labels',
      () {
    final half = d.rr.length ~/ 2;
    expect(
        sleepStagesV2(
            labels: labels,
            onsetSec: _t0,
            tsSec: d.ts,
            hr: d.hr,
            ax: d.ax,
            ay: d.ay,
            az: d.az,
            rrMs: d.rr.sublist(0, half),
            rrTsMs: d.rrTs.sublist(0, half)),
        isNull);
    expect(_run(d, labels.sublist(0, 3000)), isNull);
    expect(_run(d, List.filled(labels.length, 'wake')), isNull);
  });

  test('no movement readings at all still answers', () {
    final z = List<double>.filled(d.ts.length, 0);
    final out = sleepStagesV2(
        labels: labels,
        onsetSec: _t0,
        tsSec: d.ts,
        hr: d.hr,
        ax: z,
        ay: z,
        az: z,
        rrMs: d.rr,
        rrTsMs: d.rrTs);
    for (var i = 0; i < labels.length; i++) {
      expect(out![i] == 'wake', labels[i] == 'wake');
    }
    expect(out!.toSet(), containsAll(['light', 'deep', 'rem']));
  });

  test('whole-second stamps are turned back into beat times, gaps kept', () {
    final rr = Float64List.fromList(d.rr.sublist(0, 4000));
    // Ten minutes missing after beat 2000.
    final real = [
      for (var i = 0; i < rr.length; i++)
        d.rrTs[i] / 1000 - _t0 + (i < 2000 ? 0 : 600)
    ];
    final t = Float64List.fromList([for (final x in real) x.floorToDouble()]);
    rebuildBeatTimes(t, rr);
    for (var i = 1; i < t.length; i++) {
      expect(t[i] - real[i], inInclusiveRange(-1.01, .51), reason: 'beat $i');
      if (i == 2000) continue;
      expect(t[i] - t[i - 1], closeTo(rr[i] / 1000, .04), reason: 'beat $i');
    }
    final exact = Float64List.fromList(real);
    rebuildBeatTimes(exact, rr);
    expect(exact, real);
  });

  test('impossible beats change nothing', () {
    final rr = <double>[], rrTs = <double>[];
    for (var i = 0; i < d.rr.length; i++) {
      rr.addAll([d.rr[i], if (i % 50 == 0) 90]);
      rrTs.addAll([d.rrTs[i], if (i % 50 == 0) d.rrTs[i] + 1]);
    }
    expect(
        sleepStagesV2(
            labels: labels,
            onsetSec: _t0,
            tsSec: d.ts,
            hr: d.hr,
            ax: d.ax,
            ay: d.ay,
            az: d.az,
            rrMs: rr,
            rrTsMs: rrTs),
        _run(d, labels));
  });

  test('a label it does not know is left alone, one bad axis does not throw',
      () {
    final odd = [...labels]..fillRange(3000, 3060, 'nap');
    expect(_run(d, odd)!.sublist(3000, 3060), everyElement('nap'));
    expect(
        sleepStagesV2(
            labels: labels,
            onsetSec: _t0,
            tsSec: d.ts,
            hr: d.hr,
            ax: d.ax,
            ay: List.filled(d.ts.length, double.nan),
            az: d.az,
            rrMs: d.rr,
            rrTsMs: d.rrTs),
        isNotNull);
  });

  test('columns of different lengths are refused', () {
    expect(
        () => sleepStagesV2(
            labels: labels,
            onsetSec: _t0,
            tsSec: d.ts,
            hr: const [],
            ax: d.ax,
            ay: d.ay,
            az: d.az,
            rrMs: d.rr,
            rrTsMs: d.rrTs),
        throwsArgumentError);
  });
}
