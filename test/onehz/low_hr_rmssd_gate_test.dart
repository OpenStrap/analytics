// The jitter gate at low resting heart rate.
//
// Breathing at f cycles/beat puts the lag-1 ACF of the successive differences
// at about cos 2πf. At 46 bpm and 15 breaths/min, f ≈ 0.33 and ACF1 ≈ −0.45:
// past kNnDiffAcf1Floor with no jitter at all. The spectral exemption exists for
// that night, but it needs 20 unbroken 64-beat segments, and a strap that drops
// ~5% of beats, read through the strict ectopic filter and re-cut at every 5-min
// window edge, never hands it 20. These nights pin that the exemption can now
// see a real breathing night, and that the longer stream it reads does not let
// a noise night through, with or without stray beats in it.
import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

double _gauss(math.Random r) =>
    math.sqrt(-2 * math.log(r.nextDouble() + 1e-12)) *
    math.cos(2 * math.pi * r.nextDouble());

const _startSec = 1796100000;
const _durSec = 7 * 3600;

/// A 7 h night. [rsaMs] is the breathing swing (0 = none), [noiseMs] white
/// jitter on every beat, [drop] the share of beats the strap never delivers.
/// [ectopic] beats become a 0.7×/1.3× premature + compensatory pair, [missed]
/// beats merge into the next (a missed detection).
({List<double> rr, List<double> ts}) _night({
  required double hr,
  required int seed,
  double breathsPerMin = 15,
  double rsaMs = 0,
  double noiseMs = 5,
  bool lfWander = true,
  double drop = 0,
  double ectopic = 0,
  double missed = 0,
}) {
  final r = math.Random(seed);
  final rr = <double>[], ts = <double>[];
  final meanRr = 60000 / hr;
  var t = _startSec * 1000.0, phase = 0.0, br = breathsPerMin, amp = rsaMs;
  var lf = 0.0;
  double? pending;
  while (t < (_startSec + _durSec) * 1000.0) {
    final p0 = phase;
    phase += 2 * math.pi * (br / 60) * (meanRr / 1000);
    if ((phase / (2 * math.pi)).floor() != (p0 / (2 * math.pi)).floor()) {
      br = (breathsPerMin + _gauss(r) * 2).clamp(6, 24).toDouble();
      amp = rsaMs * (1 + _gauss(r) * .25);
    }
    if (lfWander) lf = lf * 0.97 + _gauss(r) * 8;
    var v = meanRr + amp * math.sin(phase) + lf + _gauss(r) * noiseMs;
    if (pending != null) {
      v += pending;
      pending = null;
    }
    final u = r.nextDouble();
    final beats = <double>[];
    if (u < ectopic) {
      beats.addAll([v * 0.7, v * 1.3]);
    } else if (u < ectopic + missed) {
      pending = v;
      continue;
    } else {
      beats.add(v);
    }
    for (final b in beats) {
      t += b;
      if (r.nextDouble() >= drop) {
        rr.add(b);
        ts.add(t);
      }
    }
  }
  return (rr: rr, ts: ts);
}

Metric<double> _nocturnal(({List<double> rr, List<double> ts}) n) {
  final c = correctRr(n.rr, rrTsMs: n.ts);
  final t0 = n.ts.first;
  return nocturnalRmssd(c.nn, [for (final t in c.nnTimesMs) t + t0]);
}

void main() {
  group('sleep-session RMSSD at low resting HR', () {
    // 46 bpm, 15 breaths/min (f ≈ 0.33, ACF1 ≈ −0.45), 3% of beats dropped.
    // Fixed fixtures: main refuses all three, so they pin the longer gate
    // stream. Seed 0 of the same setting is refused by both (a dropout run
    // leaves it under 20 segments) and is not pinned. Synthetic beats rarely
    // trip the strict ectopic filter, which is what fragmented the real
    // WHOOP 4 nights this was found on, so these understate the effect there.
    for (final seed in [1, 2, 3]) {
      test('46 bpm, 15 breaths/min, 3% dropped beats publishes (seed $seed)',
          () {
        final n = _night(
            hr: 46, seed: seed, breathsPerMin: 15, rsaMs: 130, drop: 0.03);
        final m = sleepSessionRmssdDetail(n.rr, n.ts,
            startSec: _startSec, endSec: _startSec + _durSec);
        expect(m.present, isTrue, reason: m.note);
        // Through the breathing line, not by ACF1 clearing the floor.
        expect(m.value!.diffAcf1!, lessThan(kNnDiffAcf1Floor));
        // A 130 ms swing at f ≈ 0.33: RMSSD ≈ 130·√2·sin(πf) ≈ 159 ms.
        expect(m.value!.rmssd, inInclusiveRange(130, 180));
      });
    }
  });

  group('the longer stream still refuses noise', () {
    final cases = <String, ({double ect, double miss})>{
      'clean': (ect: 0, miss: 0),
      '1% ectopic pairs + 1% missed': (ect: 0.01, miss: 0.01),
      '3% ectopic pairs + 2% missed': (ect: 0.03, miss: 0.02),
    };
    for (final hr in [42.0, 55.0, 75.0]) {
      for (final noise in [20.0, 60.0]) {
        cases.forEach((label, art) {
          for (final drop in [0.0, 0.05]) {
            test('white ${noise.toInt()} ms at ${hr.toInt()} bpm, $label, '
                'drop $drop', () {
              final n = _night(
                  hr: hr,
                  seed: 0,
                  noiseMs: noise,
                  lfWander: false,
                  drop: drop,
                  ectopic: art.ect,
                  missed: art.miss);
              final m = sleepSessionWindowedRmssd(n.rr, n.ts,
                  startSec: _startSec, endSec: _startSec + _durSec);
              expect(m.present, isFalse,
                  reason: 'published ${m.value} from white noise');
              final nr = _nocturnal(n);
              expect(nr.present, isFalse,
                  reason: 'nocturnalRmssd published ${nr.value} from white noise');
            });
          }
        });
      }
    }
  });

  group('typical heart rates are untouched', () {
    // Nights that cleared the floor before any of this pass straight through
    // and publish from the strict stream, as they always did.
    for (final hr in [60.0, 75.0]) {
      test('$hr bpm, 1% ectopic + 1% missed, 5% dropped', () {
        final n = _night(
            hr: hr, seed: 1, rsaMs: 40, drop: 0.05, ectopic: 0.01, missed: 0.01);
        final m = sleepSessionRmssdDetail(n.rr, n.ts,
            startSec: _startSec, endSec: _startSec + _durSec);
        expect(m.present, isTrue, reason: m.note);
        expect(m.value!.diffAcf1!, greaterThanOrEqualTo(kNnDiffAcf1Floor));
      });
    }
  });
}
