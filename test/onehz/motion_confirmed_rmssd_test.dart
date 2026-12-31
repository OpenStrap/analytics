// A slow heart breathing near half its own beat rate trips every beat-only
// jitter test. The motion sensor sees the breathing independently: the night
// publishes when the beats keep in step with it, and only then.
import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';
import 'package:openstrap_analytics/src/onehz/clinical/rmssd_gate.dart'
    show alternationShare;
import 'package:test/test.dart';

const _start = 1796100000, _dur = 6 * 3600;

double _gauss(math.Random r) =>
    math.sqrt(-2 * math.log(1 - r.nextDouble())) *
    math.cos(2 * math.pi * r.nextDouble());

/// One night: breathing drifts around [breaths]/min, the wrist rocks with it,
/// and the RR series is [rr] of (breathing phase, beat number, noise source).
({List<double> rr, List<double> ts, SleepMotion motion}) _night(
    double Function(double phase, int beat, math.Random r) rr,
    {double breaths = 18.5,
    int seed = 1}) {
  final r = math.Random(seed);
  final phase = List<double>.filled(_dur + 10, 0);
  var rate = breaths;
  for (var s = 1; s < phase.length; s++) {
    rate += (breaths - rate) * 0.02 + _gauss(r) * 0.35;
    phase[s] = phase[s - 1] + 2 * math.pi * rate / 60;
  }
  double at(double t) {
    final i = t.floor();
    return phase[i] + (phase[i + 1] - phase[i]) * (t - i);
  }

  final out = <double>[], ts = <double>[];
  var t = 0.0, slow = 0.0;
  for (var beat = 0;; beat++) {
    slow = slow * 0.8 + _gauss(r) * 30; // the slow swings of a real tachogram
    final v = rr(at(t), beat, r) + slow;
    t += v / 1000;
    if (t >= _dur) break;
    out.add(v);
    ts.add((_start + t) * 1000);
  }
  final sec = [for (var s = 0; s < _dur; s++) s];
  return (
    rr: out,
    ts: ts,
    motion: SleepMotion(
      [for (final s in sec) _start + s],
      [for (final _ in sec) 0.1 + _gauss(r) * 0.001],
      [for (final s in sec) 0.2 + 0.004 * math.sin(phase[s]) + _gauss(r) * 0.001],
      [for (final _ in sec) 0.97 + _gauss(r) * 0.001],
    ),
  );
}

// 42 bpm with a strong breathing swing and some beat jitter.
double _slowHeart(double phase, int beat, math.Random r) =>
    1430 + 90 * math.sin(phase) + _gauss(r) * 25;

Metric<SessionRmssd> _run(
        ({List<double> rr, List<double> ts, SleepMotion motion}) n,
        {SleepMotion? motion}) =>
    sleepSessionRmssdDetail(n.rr, n.ts,
        startSec: _start, endSec: _start + _dur, motion: motion);

void main() {
  test('breathing near half the beat rate: refused alone, published with motion',
      () {
    final n = _night(_slowHeart);
    final alone = _run(n);
    expect(alone.present, isFalse);
    expect(alone.note, startsWith('rmssd_refused:'));

    final m = _run(n, motion: n.motion);
    expect(m.present, isTrue, reason: m.note);
    expect(m.confidence, 0.3);
    expect(m.note, contains('motion sensor'));
    // RMSSD of a 90 ms swing at f = 18.5/42 cycles/beat, plus 25 ms jitter:
    // sqrt((90·√2·sin(πf))² + 2·25²) ≈ 130 ms.
    expect(m.value!.rmssd, inInclusiveRange(118, 142));
  });

  test('beats that ignore the breathing stay refused', () {
    var walk = 0.0;
    final cases = <String, double Function(double, int, math.Random)>{
      'white jitter': (p, b, r) => 1430 + _gauss(r) * 70,
      'alternation': (p, b, r) =>
          1430 + (b.isEven ? 60 : -60) + _gauss(r) * 15,
      // Same rate as the breathing on average, but tied to the beat.
      'a rhythm locked to the beat at the breathing rate': (p, b, r) {
        walk += 18.5 / 42 + _gauss(r) * 0.08;
        return 1430 + 90 * math.sin(2 * math.pi * walk) + _gauss(r) * 25;
      },
    };
    cases.forEach((label, rr) {
      final n = _night(rr);
      // Only a refused night reaches the motion check at all.
      expect(_run(n).present, isFalse, reason: '$label, alone');
      expect(_run(n, motion: n.motion).present, isFalse, reason: label);
    });
  });

  test('breathing buried in jitter stays refused, coherent or not', () {
    final n = _night(
        (p, b, r) => 1430 + 60 * math.sin(p) + _gauss(r) * 110);
    expect(_run(n, motion: n.motion).present, isFalse);
  });

  test('a detector alternating on top of real breathing stays refused', () {
    // The breathing is there and coherent, but the alternation would be most of
    // the RMSSD: ~130 ms where the breathing alone gives ~50.
    for (final breaths in [14.0, 18.5]) {
      var side = 1.0;
      final n = _night((p, b, r) {
        if (r.nextDouble() > 0.05) side = -side;
        return 1430 + 40 * math.sin(p) + side * 60 + _gauss(r) * 15;
      }, breaths: breaths);
      expect(_run(n, motion: n.motion).present, isFalse, reason: '$breaths/min');
    }
  });

  test('a steady alternation under strong breathing stays refused', () {
    // Breathing alone gives ~86 ms and carries a third of the RMSSD², enough
    // for its own floor; the alternation makes it ~148.
    for (final side in [60.0, 35.0]) {
      final n = _night(
          (p, b, r) =>
              1430 + 70 * math.sin(p) + (b.isEven ? side : -side) + _gauss(r) * 5,
          breaths: 14);
      expect(_run(n, motion: n.motion).present, isFalse, reason: '±$side ms');
    }
  });

  test('an alternation confined to the end of each run is read', () {
    List<double> run(int n, int from) => [
          for (var i = 0; i < n; i++)
            i < from ? 20 * math.sin(i * 1.3) : (i.isEven ? 120.0 : -120.0)
        ];
    // 28 differences past the last whole block of 32.
    expect(alternationShare([run(220, 220)]), lessThan(0.05));
    expect(alternationShare([run(220, 192)]), greaterThan(0.5));
    // Runs too short to read, holding most of the energy: no answer.
    expect(alternationShare([run(64, 64), run(20, 0)]), isNull);
  });

  // Beat number where window 44 of 72 starts, at ~1430 ms a beat.
  const late = 44 * 300 * 1000 ~/ 1430;

  test('alternating windows do not ride in on the clean ones', () {
    var side = 1.0;
    final n = _night((p, b, r) {
      if (b < late) return 1430 + 90 * math.sin(p) + _gauss(r) * 25;
      side = -side;
      return 1430 + 40 * math.sin(p) + side * 90 + _gauss(r) * 15;
    }, breaths: 14);
    expect(_run(n).present, isFalse);
    final m = _run(n, motion: n.motion);
    expect(m.present, isTrue, reason: m.note);
    // The clean windows alone: sqrt((90·√2·sin(π/3))² + 2·25²) ≈ 116 ms. With
    // the alternating ones in it the mean is past 135.
    expect(m.value!.rmssd, inInclusiveRange(104, 126));
    expect(m.value!.windows, lessThanOrEqualTo(46));
  });

  test('windows without motion do not lower the noise of the ones kept', () {
    var side = 1.0;
    final n = _night((p, b, r) {
      side = -side;
      return b < late
          ? 1430 + side * 90 + _gauss(r) * 5
          : 1430 + 65 * math.sin(p) + _gauss(r) * 100; // noise share ~0.76
    }, breaths: 14);
    final m = n.motion;
    List<double> cut(List<double> v) =>
        [for (var s = 0; s < v.length; s++) s < 44 * 300 ? 0 : v[s]];
    final got = _run(n,
        motion: SleepMotion(m.tsSec, cut(m.ax), cut(m.ay), cut(m.az)));
    expect(got.present, isFalse, reason: '${got.value?.rmssd}');
  });

  test("another night's motion, a moving wrist and absent samples say nothing",
      () {
    final n = _night(_slowHeart);
    expect(_run(n, motion: _night(_slowHeart, seed: 2).motion).present, isFalse);
    final m = n.motion;
    final r = math.Random(3);
    expect(
        _run(n,
            motion: SleepMotion(m.tsSec, m.ax,
                [for (final v in m.ay) v + _gauss(r) * 0.2], m.az)).present,
        isFalse);
    final zero = List<double>.filled(m.tsSec.length, 0);
    expect(_run(n, motion: SleepMotion(m.tsSec, zero, zero, zero)).present,
        isFalse);
    expect(_run(n, motion: const SleepMotion([], [], [], [])).present, isFalse);
  });

  test('a night that publishes without motion keeps its exact value', () {
    // 58 bpm, 14 breaths/min: ACF1 is nowhere near the floor.
    final n = _night(
        (p, b, r) => 1034 + 50 * math.sin(p) + _gauss(r) * 5, breaths: 14);
    final a = _run(n), b = _run(n, motion: n.motion);
    expect(a.present, isTrue, reason: a.note);
    expect(b.value!.rmssd, a.value!.rmssd);
    expect(b.confidence, a.confidence);
    expect(b.note, a.note);
  });
}
