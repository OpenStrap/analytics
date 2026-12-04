// lombScargle computes each frequency in one trig-free pass, stepping the
// per-point (cos, sin) by rotation on a uniform grid. This pins it to the
// textbook two-pass form (explicit τ, then explicit cos/sin of ω(t − τ)) on
// uniform and non-uniform grids, epoch-scale times, long grids that cross many
// re-seeds, and points that sit on a node of the frequency.
import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

/// The previous implementation, kept as the reference.
List<double> _reference(List<double> t, List<double> y, List<double> freqsHz) {
  final n = t.length;
  final my = y.reduce((a, b) => a + b) / n;
  final yc = [for (final v in y) v - my];
  var tMin = t[0], tMax = t[0];
  for (final ti in t) {
    tMin = math.min(tMin, ti);
    tMax = math.max(tMax, ti);
  }
  final psdScale = 2.0 * (tMax - tMin) / (n - 1);
  final t0 = t[0];
  final out = <double>[];
  for (final fHz in freqsHz) {
    final w = 2 * math.pi * fHz;
    if (w == 0) {
      out.add(0);
      continue;
    }
    var sin2 = 0.0, cos2 = 0.0;
    for (final ti in t) {
      sin2 += math.sin(2 * w * (ti - t0));
      cos2 += math.cos(2 * w * (ti - t0));
    }
    final tau = math.atan2(sin2, cos2) / (2 * w);
    var cNum = 0.0, cDen = 0.0, sNum = 0.0, sDen = 0.0;
    for (var i = 0; i < n; i++) {
      final arg = w * ((t[i] - t0) - tau);
      final c = math.cos(arg), s = math.sin(arg);
      cNum += yc[i] * c;
      cDen += c * c;
      sNum += yc[i] * s;
      sDen += s * s;
    }
    final term1 = cDen == 0 ? 0.0 : (cNum * cNum) / cDen;
    final term2 = sDen == 0 ? 0.0 : (sNum * sNum) / sDen;
    out.add(0.5 * (term1 + term2) * psdScale);
  }
  return out;
}

/// Beat-like times: an RR series around [rrMs] with breathing and jitter,
/// starting at [t0Sec] (epoch scale when large), in seconds.
({List<double> t, List<double> y}) _beats(int n, int seed,
    {double rrMs = 1000, double t0Sec = 0}) {
  final r = math.Random(seed);
  final t = <double>[], y = <double>[];
  var clock = t0Sec;
  for (var i = 0; i < n; i++) {
    final rr = rrMs + 60 * math.sin(2 * math.pi * i / 4.3) + 25 * (r.nextDouble() - 0.5);
    clock += rr / 1000;
    t.add(clock);
    y.add(rr);
  }
  return (t: t, y: y);
}

void _expectClose(List<double> t, List<double> y, List<double> f) {
  final got = lombScargle(t, y, f)!.spectrum;
  final want = _reference(t, y, f);
  expect(got.length, want.length);
  final peak = want.reduce(math.max);
  for (var k = 0; k < want.length; k++) {
    expect(got[k].freqHz, f[k] == 0 ? 0 : f[k]);
    // Relative to the bin, with a floor relative to the spectrum's peak so
    // bins at rounding level do not demand relative agreement.
    expect(got[k].psd, closeTo(want[k], 1e-9 * want[k].abs() + 1e-12 * peak),
        reason: 'bin $k at ${f[k]} Hz');
  }
}

void main() {
  final uniform = [for (var k = 1; k <= 1600; k++) k * 0.00025]; // 0.00025..0.4 Hz
  final nonUniform = [for (var k = 1; k <= 400; k++) 0.0003 * math.pow(k, 1.3)];

  test('uniform grid matches the two-pass reference', () {
    final b = _beats(3000, 1);
    _expectClose(b.t, b.y, uniform);
  });

  test('uniform grid on epoch-scale times', () {
    final b = _beats(3000, 2, t0Sec: 1796100000);
    _expectClose(b.t, b.y, uniform);
  });

  test('non-uniform grid takes the exact-trig path and matches', () {
    final b = _beats(1500, 3, rrMs: 1400);
    _expectClose(b.t, b.y, nonUniform);
  });

  test('a grid that starts at 0 Hz keeps the 0 bin and the recurrence', () {
    final b = _beats(800, 4);
    _expectClose(b.t, b.y, [for (var k = 0; k < 200; k++) k * 0.002]);
  });

  test('a two-point grid and a one-point grid', () {
    final b = _beats(300, 5);
    _expectClose(b.t, b.y, [0.1, 0.25]);
    _expectClose(b.t, b.y, [0.2]);
  });

  test('evenly sampled at Nyquist: the empty sine term is 0, not residue', () {
    // t = 0..n-1 s and an alternating ±1 series at f = 0.5 Hz: every
    // sin ω(t − τ) is 0 exactly, so only the cosine term exists and the PSD
    // is ½·(Σy²)·2Δt = 256. The two-pass form read the sine term as
    // residue/residue (~1e-16 per point) and published 292.3; the closed form
    // treats a denominator at rounding level as empty.
    final t = [for (var i = 0; i < 256; i++) i.toDouble()];
    final y = [for (var i = 0; i < 256; i++) i.isEven ? 1.0 : -1.0];
    final got = lombScargle(t, y, [0.5])!.spectrum.single.psd;
    expect(got, closeTo(256, 1e-9));
    expect(_reference(t, y, [0.5]).single, isNot(closeTo(256, 1)));
  });

  test('below Nyquist on the same even grid matches the reference', () {
    final t = [for (var i = 0; i < 256; i++) i.toDouble()];
    final y = [for (var i = 0; i < 256; i++) math.sin(i * 0.9) + 0.3 * math.cos(i * 2.1)];
    _expectClose(t, y, [for (var k = 1; k < 120; k++) k / 256]);
  });

  test('incremental agrees with batch at Nyquist: no residue/residue power', () {
    final t = [for (var i = 0; i < 256; i++) i.toDouble()];
    final y = [for (var i = 0; i < 256; i++) i.isEven ? 1.0 : -1.0];
    final inc = IncrementalLombScargle([0.5]).sync(t, y)!.spectrum.single.psd;
    final batch = lombScargle(t, y, [0.5])!.spectrum.single.psd;
    expect(inc, closeTo(batch, 1e-9 * batch));
  });

  test('a NaN in the grid costs its own bin, not every bin after it', () {
    final b = _beats(1500, 5);
    final grid = [for (var k = 1; k <= 200; k++) k * 0.002];
    grid[1] = double.nan;
    final got = lombScargle(b.t, b.y, grid)!.spectrum;
    final want = _reference(b.t, b.y, grid);
    expect(got[1].psd.isNaN, isTrue);
    for (var k = 0; k < grid.length; k++) {
      if (k == 1) continue;
      expect(got[k].psd, closeTo(want[k], 1e-9 * want[k].abs() + 1e-12),
          reason: 'bin $k');
    }
  });

  test('an infinite frequency fails the uniform check, not inherits a bin', () {
    final b = _beats(1500, 6);
    // Last, so its own tolerance (1e-12·|f|) is infinite too.
    final grid = [for (var k = 1; k <= 40; k++) k * 0.005]..[39] = double.infinity;
    final got = lombScargle(b.t, b.y, grid)!.spectrum;
    final want = _reference(b.t, b.y, grid);
    expect(got[39].psd.isFinite, isFalse);
    for (var k = 0; k < grid.length; k++) {
      if (k == 39) continue;
      expect(got[k].psd, closeTo(want[k], 1e-9 * want[k].abs() + 1e-12),
          reason: 'bin $k');
    }
  });

  test('a grid uniform only to 3e-13 Hz still matches at every labelled bin', () {
    // Spacing error inside the old per-step tolerance; the recurrence would
    // evaluate up to 31 steps of it away from the label (~9e-12 Hz), which
    // over 30,000 s is ~1.7e-6 rad of phase.
    final t = [for (var i = 0; i <= 30000; i++) i.toDouble()];
    final y = [for (var i = 0; i <= 30000; i++) math.sin(i * 2.2) + 0.5 * math.cos(i * 0.31 + 1)];
    // Every step after the first is 3e-13 Hz long: each passes the per-step
    // tolerance, but the drift from the first step adds up between re-seeds.
    final grid = [0.33];
    for (var k = 1; k < 64; k++) {
      grid.add(grid.last + 0.001 + (k == 1 ? 0 : 3e-13));
    }
    final got = lombScargle(t, y, grid)!.spectrum;
    final want = _reference(t, y, grid);
    for (var k = 0; k < grid.length; k++) {
      expect(got[k].psd, closeTo(want[k], 1e-8 * want[k].abs() + 1e-12),
          reason: 'bin $k');
    }
  });

  test('a small but real sine direction keeps its power (ω·span ≪ 1)', () {
    final t = [0.0, 1.0, 2.0, 3.0];
    final y = [-1.5, -0.5, 0.5, 1.5];
    final got = lombScargle(t, y, [1e-8])!.spectrum.single.psd;
    final want = _reference(t, y, [1e-8]).single;
    expect(want, greaterThan(1));
    expect(got, closeTo(want, 1e-6 * want));
  });
}
