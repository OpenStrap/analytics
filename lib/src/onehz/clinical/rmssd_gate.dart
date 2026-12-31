// Rejection and breathing-line exemption thresholds are an internal rule.
// Welch 1967 spectral estimation; Hirsch & Bishop 1981 provides the
// breathing/RSA basis. This is hrvTime()'s existing internal jitter policy,
// ESTIMATE with low confidence, not a published classifier. Shared formulas
// preserve the calculation; reordered sums can change decisions within rounding
// of a threshold.
// CLINICAL — the spectral half of the RMSSD jitter gate, as pieces.
//
// `hrvTime`, `nocturnalRmssd` and `sleepSessionWindowedRmssd` (hrv_time.dart)
// read the successive-difference runs themselves when the lag-1 ACF is under
// [kNnDiffAcf1Floor]: a respiratory line on a low white floor exempts the night
// ([nnDiffNoiseShare]), and a refused night may still publish from the 5-min
// windows on a breathing line steady in Hz. Both reduce to sums over Welch
// segments, so this file holds them as SUMS plus the decisions over those
// sums, written once: the batch fills the sums from the runs in hand, and
// `hrvTimeAggregator` fills the same sums from mergeable per-chunk state.
//
// Not exported from `onehz.dart`.

import 'dart:math' as math;
import 'dart:typed_data';

import '../util.dart';
import 'hrv_time.dart' show kNnDiffNoiseShareCeiling;

/// Welch segment length (beats) of the noise-share spectrum, the first and last
/// bins of its 0.15–0.5 cycles/beat band.
const int kNoiseSegment = 64, kNoiseLoBin = 10, kNoiseHiBin = kNoiseSegment ~/ 2;

/// The segment's Hann window (symmetric, n − 1 in the denominator).
final List<double> noiseHann = [
  for (var i = 0; i < kNoiseSegment; i++)
    0.5 - 0.5 * math.cos(2 * math.pi * i / (kNoiseSegment - 1))
];

final double _noiseHannSq = () {
  var w2 = 0.0;
  for (final x in noiseHann) {
    w2 += x * x;
  }
  return w2;
}();

final List<List<double>> _cosT = [
  for (var k = kNoiseLoBin; k <= kNoiseHiBin; k++)
    [for (var i = 0; i < kNoiseSegment; i++) math.cos(2 * math.pi * k * i / kNoiseSegment)]
];
final List<List<double>> _sinT = [
  for (var k = kNoiseLoBin; k <= kNoiseHiBin; k++)
    [for (var i = 0; i < kNoiseSegment; i++) math.sin(2 * math.pi * k * i / kNoiseSegment)]
];

/// Adds the Welch segment `x[s .. s + 63]` (RR levels integrated from the
/// differences) to [psd] (bins [kNoiseLoBin]..[kNoiseHiBin]) and returns its
/// band power.
double addNoiseSegment(List<double> x, int s, List<double> psd) {
  const n = kNoiseSegment;
  var m = 0.0;
  for (var i = 0; i < n; i++) {
    m += x[s + i];
  }
  m /= n;
  final v = [for (var i = 0; i < n; i++) (x[s + i] - m) * noiseHann[i]];
  var p = 0.0;
  for (var k = kNoiseLoBin; k <= kNoiseHiBin; k++) {
    final c = _cosT[k - kNoiseLoBin], sn = _sinT[k - kNoiseLoBin];
    var re = 0.0, im = 0.0;
    for (var i = 0; i < n; i++) {
      re += v[i] * c[i];
      im -= v[i] * sn[i];
    }
    psd[k] += re * re + im * im;
    p += re * re + im * im;
  }
  return p;
}

/// The sums [nnDiffNoiseShare] decides on.
class NoiseShareSums {
  final List<double> psd = List<double>.filled(kNoiseHiBin + 1, 0.0);
  int segs = 0, nd = 0;
  double ssd = 0.0, wsd = 0.0, wsum = 0.0, pSum = 0.0, p2Sum = 0.0;

  /// One contiguous run of differences, in the batch's own order.
  void addRun(List<double> r) {
    const n = kNoiseSegment;
    for (final d in r) {
      ssd += d * d;
      nd++;
    }
    // Integrate the run back to RR levels (up to a constant the mean removes).
    final x = List<double>.filled(r.length + 1, 0.0);
    for (var i = 0; i < r.length; i++) {
      x[i + 1] = x[i] + r[i];
    }
    final cov = List<double>.filled(x.length, 0.0); // Σ w² per sample
    for (var s = 0; s + n <= x.length; s += n ~/ 2) {
      for (var i = 0; i < n; i++) {
        cov[s + i] += noiseHann[i] * noiseHann[i];
      }
      final p = addNoiseSegment(x, s, psd);
      pSum += p;
      p2Sum += p * p;
      segs++;
    }
    for (var i = 0; i < r.length; i++) {
      final c = (cov[i] + cov[i + 1]) / 2;
      wsd += c * r[i] * r[i];
      wsum += c;
    }
  }
}

/// The white-noise share from [s] (see [nnDiffNoiseShare] in hrv_time.dart for
/// what it measures and every refusal). [lattice] says whether the differences
/// sit on a coarse beat-time grid ([coarseLattice]); it is only asked when
/// the counts allow a verdict.
double? noiseShareFrom(NoiseShareSums s,
    {required bool Function() lattice, int minSegments = 20}) {
  final segs = s.segs;
  if (segs < minSegments || s.ssd == 0 || s.wsd == 0) return null;
  if (lattice()) return null;
  // One loud stretch dominates the average: count segments by power, not number.
  if (s.pSum * s.pSum / s.p2Sum < 0.75 * minSegments) return null;
  final band = s.psd.sublist(kNoiseLoBin);
  var peak = 0;
  for (var k = 1; k < band.length; k++) {
    if (band[k] > band[peak]) peak = k;
  }
  if (peak + kNoiseLoBin >= kNoiseHiBin - 1) return null; // ~0.477–0.5 band
  if (band.last > 0.2 * band[peak]) return null; // hump on Nyquist
  final med = median(band)!;
  if (band[peak] < 4.5 * med) return null; // no line, no exemption
  final floor = med / segs / _noiseHannSq;
  final vetted = s.wsd / s.wsum, all = s.ssd / s.nd;
  // 1 − (structured share of RMSSD²); equals 2σ²/mean(d²) when stationary.
  return 1 - (vetted - 2 * floor) / math.max(vetted, all);
}

/// True when every successive difference is a whole multiple of one step q
/// (the smallest |d| over 1e-6) and the mean squared difference [msd] is under
/// 2q². [magnitudes] are the |d| values (repeats change nothing), in any
/// order. See hrv_time.dart `_onCoarseLattice` for why.
bool coarseLattice(Iterable<double> magnitudes, double msd) {
  var q = double.infinity;
  for (final a in magnitudes) {
    if (a > 1e-6 && a < q) q = a;
  }
  if (q.isInfinite || msd >= 2 * q * q) return false;
  for (final a in magnitudes) {
    final k = a / q;
    if ((k - k.roundToDouble()).abs() > 1e-3) return false;
  }
  return true;
}

/// The breathing-line test's Hann window (128 beats).
final List<double> hann128 = [
  for (var i = 0; i < 128; i++) 0.5 - 0.5 * math.cos(2 * math.pi * i / 127)
];
final double _hann128Sq = hann128.fold(0.0, (a, w) => a + w * w);

/// The cycles-per-beat axis the breathing-line test pools on: 0.15–0.5
/// cycles/beat at the night's median beat.
final List<double> breathingAxis = [for (var j = 38; j <= 128; j++) j / 256];

/// Welch power (128-beat Hann, 50 % overlap, averaged over segments) of one
/// window's RR, rebuilt from its difference runs, at cycles-per-beat
/// frequencies [f]. Null when no run holds a full segment.
List<double>? windowPsd(List<List<double>> diffRuns, List<double> f) {
  const n = 128;
  final p = List<double>.filled(f.length, 0.0);
  var segs = 0;
  final cs = Float64List(f.length), ss = Float64List(f.length);
  for (var j = 0; j < f.length; j++) {
    cs[j] = math.cos(2 * math.pi * f[j]);
    ss[j] = math.sin(2 * math.pi * f[j]);
  }
  final v = Float64List(n);
  for (final r in diffRuns) {
    final x = List<double>.filled(r.length + 1, 0.0);
    for (var i = 0; i < r.length; i++) {
      x[i + 1] = x[i] + r[i];
    }
    for (var s = 0; s + n <= x.length; s += n ~/ 2) {
      var m = 0.0;
      for (var i = 0; i < n; i++) {
        m += x[s + i];
      }
      m /= n;
      for (var i = 0; i < n; i++) {
        v[i] = (x[s + i] - m) * hann128[i];
      }
      for (var j = 0; j < f.length; j++) {
        final c = cs[j], sn = ss[j];
        var cr = 1.0, ci = 0.0, re = 0.0, im = 0.0;
        for (var i = 0; i < n; i++) {
          final vi = v[i];
          re += vi * cr;
          im += vi * ci;
          final t = cr * c - ci * sn;
          ci = cr * sn + ci * c;
          cr = t;
        }
        p[j] += re * re + im * im;
      }
      segs++;
    }
  }
  return segs == 0 ? null : [for (final v in p) v / segs];
}

/// The breathing-line test over [windows] 5-min windows, each read through
/// callbacks so a caller can hold its windows as runs or as sums:
/// [psdAt] is the window's [windowPsd] at the given frequencies (null without
/// a full segment), [diffs] its difference count, [addSquares] adds its
/// squared differences to a running total (in the caller's order), [meanRrMs]
/// its mean RR. [allSsd] / [allNd] are the squared differences and their count
/// over every window, and [lattice] is [coarseLattice] over every window's
/// differences at the mean square it is given. Returns the indices of the
/// windows whose own peak sits on the line, or null. See hrv_time.dart
/// `_steadyBreathingWindows` for the method.
List<int>? steadyBreathingFrom({
  required int windows,
  required List<double> meanRrMs,
  required List<double>? Function(int w, List<double> f) psdAt,
  required int Function(int w) diffs,
  required double Function(int w, double acc) addSquares,
  required double allSsd,
  required int allNd,
  required bool Function(double msd) lattice,
}) {
  if (allNd == 0 || lattice(allSsd / allNd)) return null;
  final ref = median([for (final m in meanRrMs) if (m > 0) m]);
  if (ref == null) return null;
  final fc = breathingAxis;
  final byBeat = List<double>.filled(fc.length, 0.0);
  final byHz = List<double>.filled(fc.length, 0.0);
  final cover = List<int>.filled(fc.length, 0);
  final peakHz = <int, double>{}; // window -> its own peak, cycles per ms
  final psd = <int, List<double>>{}; // window -> its cycles-per-beat PSD
  for (var w = 0; w < windows; w++) {
    if (meanRrMs[w] <= 0) continue;
    final pb = psdAt(w, fc);
    if (pb == null) continue;
    final norm = median(pb)!;
    if (norm <= 0) continue;
    final k = meanRrMs[w] / ref;
    final fh = [for (final f in fc) f * k];
    final ph = psdAt(w, fh)!;
    var best = -1;
    for (var j = 0; j < fc.length; j++) {
      byBeat[j] += pb[j] / norm;
      if (fh[j] > 0.5) continue;
      byHz[j] += ph[j] / norm;
      cover[j]++;
      if (best < 0 || ph[j] > ph[best]) best = j;
    }
    if (best >= 0) peakHz[w] = fc[best] / ref;
    psd[w] = pb;
  }
  final nw = peakHz.length;
  if (nw < 12) return null;
  final bins = [for (var j = 0; j < fc.length; j++) if (cover[j] == nw) j];
  if (bins.length < 20) return null;
  final hz = [for (final j in bins) byHz[j]];
  final bt = [for (final j in bins) byBeat[j]];
  var pk = 0;
  for (var i = 1; i < hz.length; i++) {
    if (hz[i] > hz[pk]) pk = i;
  }
  if (pk == 0 || pk == hz.length - 1) return null;
  final f0 = fc[bins[pk]] / ref;
  final brpm = f0 * 60000;
  if (brpm < 8 || brpm > 30) return null;
  // Same bins, same normalisation: the line must stand taller aligned in Hz
  // than the beat pooling stands anywhere within ±12 bins of it.
  var near = 0.0;
  for (var i = math.max(0, pk - 12); i <= math.min(bt.length - 1, pk + 12); i++) {
    near = math.max(near, bt[i]);
  }
  // The pooled noise ripple shrinks as 1/√windows, so the bar does too.
  final promHz = hz[pk] / median(hz)!;
  if (promHz < math.max(2.5, 1.5 + 7 / math.sqrt(nw))) return null;
  if (promHz < 1.1 * near / median(bt)!) return null;
  // Alternation lives at Nyquist on the beat axis, outside these bins.
  if (byBeat.last / median(bt)! >= 0.5 * promHz) return null;
  final keep = [
    for (final e in peakHz.entries)
      if (math.log(e.value / f0).abs() <= 0.15) e.key
  ];
  if (keep.length < 6) return null;
  // Jitter that fails the gate would still be most of the number: same
  // ceiling as the noise share, over the kept windows (see hrv_time.dart).
  var lo = double.infinity, hi = 0.0;
  for (final w in keep) {
    lo = math.min(lo, peakHz[w]!);
    hi = math.max(hi, peakHz[w]!);
  }
  var sq = 0.0, nAll = 0;
  final acc = List<double>.filled(fc.length, 0.0);
  final wt = List<double>.filled(fc.length, 0.0);
  for (final w in keep) {
    sq = addSquares(w, sq);
    final n = diffs(w);
    nAll += n;
    final a = lo * meanRrMs[w] - 3 / 128, b = hi * meanRrMs[w] + 3 / 128;
    for (var j = 0; j < fc.length; j++) {
      if (fc[j] > a && fc[j] < b) continue;
      acc[j] += n * psd[w]![j] / (2 - 2 * math.cos(2 * math.pi * fc[j]));
      wt[j] += n;
    }
  }
  var floor = double.infinity;
  for (var j = 8; j < fc.length - 8; j++) {
    var s = 0.0, m = 0;
    for (var i = j - 8; i <= j + 8; i++) {
      if (wt[i] < nAll / 2) break;
      s += acc[i] / wt[i];
      m++;
    }
    if (m == 17) floor = math.min(floor, s / 17);
  }
  if (floor == double.infinity) return null;
  // The lowest stretch of a noisy curve reads below its mean; 1.1 puts the
  // floor back at these pooled sizes, so jitter alone is not undercounted.
  final noise = 1.1 * 6 * floor / _hann128Sq * nAll;
  return noise < kNnDiffNoiseShareCeiling * sq ? keep : null;
}

/// The wrist's 1 Hz acceleration (g) over the sleep session, parallel lists.
/// A second reading of exactly (0, 0, 0) is an absent sample, not a still wrist.
class SleepMotion {
  final List<int> tsSec;
  final List<double> ax, ay, az;
  const SleepMotion(this.tsSec, this.ax, this.ay, this.az);
}

/// Magnitude-squared coherence a window, and the median window, must reach.
/// ESTIMATE: ours. Unrelated series read ~1/9 over the nine segments of a
/// window. On 38 real nights from 8 straps the median window read 0.42–0.92;
/// the same nights with their beats replaced by white jitter, or by a rhythm
/// locked to the beat at 0.42 cycles, read 0.05–0.16.
const double kBreathingCoherenceFloor = 0.3;

/// Median share of a window's RMSSD² the in-step breathing must account for.
/// ESTIMATE: ours, about half of what a clean night reads. It never nears 1:
/// a breathing rate that wanders inside a minute leaves the single frequency
/// tested. Of the 27 nights in that set the beat-only gate publishes, 26 read
/// 0.18–0.32; an alternation twice the size of the breathing reads under 0.1.
const double kBreathingShareFloor = 0.15;

/// Most of the RMSSD² a steady beat-to-beat alternation may supply on a night
/// published on its motion ([alternationShare]). ESTIMATE: ours. At 0.2 it adds
/// at most 12 % to the RMSSD. 290 real nights the beats alone clear read 0.01 to
/// 0.07, the 8 published on motion 0.02 to 0.11.
const double kAlternationShareCeiling = 0.2;

const int _altBlock = 32; // beats
const int _cohSeg = 60, _cohHop = 30, _cohSegs = 9; // 9 segments = 300 s
const int _cohMinWindows = 12;
// 8..30 breaths/min, 1 apart; the outer two only bound the peak.
final List<double> _cohHz = [for (var b = 8; b <= 30; b++) b / 60];
double _cohHann(double t) => 0.5 - 0.5 * math.cos(2 * math.pi * t / _cohSeg);
final List<List<(double, double)>> _cohBasis = [
  for (final f in _cohHz)
    [
      for (var i = 0; i < _cohSeg; i++)
        (
          _cohHann(i.toDouble()) * math.cos(2 * math.pi * f * i),
          _cohHann(i.toDouble()) * math.sin(2 * math.pi * f * i)
        )
    ]
];

/// Which 5-min windows of a session hold beats that move in step with the
/// breathing the motion sensor sees; null unless the night as a whole does.
///
/// The chest moves the wrist at the breathing rate, and respiratory sinus
/// arrhythmia (Hirsch & Bishop 1981) moves the RR interval at the same rate
/// with a steady phase. So per window the breathing rate is read off the
/// acceleration alone, and the RR series is asked, at that one frequency,
/// whether its phase follows the motion's (Welch-averaged coherence). Beat
/// timing jitter, alternation and rhythms tied to the beat know nothing of the
/// wrist, so they stay at chance even when their rate happens to match.
///
/// Coherence at the breathing rate says nothing about what else is in the
/// window: a detector alternating between two beat positions on top of real
/// breathing is coherent too, and would own the RMSSD. So the in-step breathing
/// also has to carry its part of the squared differences
/// ([kBreathingShareFloor]), across the night and in the windows kept.
///
/// [windows] holds, by window index, the raw beats (beat-end second from the
/// window's start, RR ms) and the window's RMSSD. Ceiling: a sensor whose beat
/// times are themselves shifted by breathing motion would be coherent too.
List<int>? breathingCoherentWindows(
  SleepMotion motion,
  Map<int, ({List<double> tSec, List<double> rrMs, double rmssd})> windows, {
  required int startSec,
}) {
  final n = motion.tsSec.length;
  if (motion.ax.length != n || motion.ay.length != n || motion.az.length != n) {
    return null;
  }
  // Window -> second of the window -> sample index.
  final at = <int, Int32List>{};
  for (var i = 0; i < n; i++) {
    final s = motion.tsSec[i] - startSec;
    final x = motion.ax[i], y = motion.ay[i], z = motion.az[i];
    if (s < 0 || !windows.containsKey(s ~/ 300)) continue;
    if (!(x.isFinite && y.isFinite && z.isFinite)) continue;
    if (x == 0 && y == 0 && z == 0) continue;
    (at[s ~/ 300] ??= Int32List(300)..fillRange(0, 300, -1))[s % 300] = i;
  }
  final axes = [motion.ax, motion.ay, motion.az];
  final coherence = <int, double>{};
  final shares = <int, double>{};
  for (final e in at.entries) {
    final c = _windowCoherence(axes, e.value, windows[e.key]!);
    final rmssd = windows[e.key]!.rmssd;
    if (c == null || rmssd <= 0) continue;
    coherence[e.key] = c.coherence;
    shares[e.key] = c.msd / (rmssd * rmssd);
  }
  if (coherence.length < _cohMinWindows) return null;
  if (median(coherence.values.toList())! < kBreathingCoherenceFloor) return null;
  if (median(shares.values.toList())! < kBreathingShareFloor) return null;
  final keep = [
    for (final e in coherence.entries)
      // Half the floor for one window: a single share is noisy, and asking for
      // the whole of it would pick the windows with the lowest RMSSD.
      if (e.value >= kBreathingCoherenceFloor &&
          shares[e.key]! >= kBreathingShareFloor / 2)
        e.key
  ]..sort();
  if (keep.length < _cohMinWindows) return null;
  return median([for (final w in keep) shares[w]!])! < kBreathingShareFloor
      ? null
      : keep;
}

/// Share of the mean squared successive difference in [diffRuns] that a steady
/// beat-to-beat alternation supplies; null when runs shorter than [_altBlock]
/// hold more than half of it.
///
/// Per block, the differences are averaged with their sign flipped every beat:
/// an alternation of any size survives whole and everything slower or faster
/// than half the beat rate cancels, so its square over the block's own mean
/// square is the alternation's share. Breathing within about one cycle a block
/// of half the beat rate reads as alternation too: there the two look the same.
double? alternationShare(List<List<double>> diffRuns) {
  var alt = 0.0, all = 0.0, unread = 0.0, total = 0.0;
  for (final r in diffRuns) {
    final sq = r.fold(0.0, (s, d) => s + d * d);
    total += sq;
    if (r.length < _altBlock) {
      unread += sq;
      continue;
    }
    // The last block ends on the run's last difference, overlapping the one
    // before it, so the tail is read at the same length as the rest.
    for (var b = 0; b < r.length; b += _altBlock) {
      final o = math.min(b, r.length - _altBlock);
      var a = 0.0, e = 0.0;
      for (var i = 0; i < _altBlock; i++) {
        final d = r[o + i];
        a += i.isEven ? d : -d;
        e += d * d;
      }
      alt += a * a / _altBlock;
      all += e;
    }
  }
  return all > 0 && unread <= total / 2 ? alt / all : null;
}

/// Null when the window is not still, or holds too few samples or beats.
/// `msd` is what the in-step breathing alone adds to the window's mean squared
/// successive difference (ms²).
({double coherence, double msd})? _windowCoherence(
    List<List<double>> axes,
    Int32List sample,
    ({List<double> tSec, List<double> rrMs, double rmssd}) beats) {
  // Per axis and segment, the acceleration less its mean (absent = 0).
  final seg = [for (final _ in axes) <Float64List>[]];
  for (var s = 0; s < _cohSegs; s++) {
    final o = s * _cohHop;
    for (var c = 0; c < axes.length; c++) {
      var sum = 0.0, k = 0;
      for (var i = 0; i < _cohSeg; i++) {
        if (sample[o + i] < 0) continue;
        sum += axes[c][sample[o + i]];
        k++;
      }
      if (k < _cohSeg - 2) return null;
      final v = Float64List(_cohSeg);
      for (var i = 0; i < _cohSeg; i++) {
        if (sample[o + i] < 0) continue;
        v[i] = axes[c][sample[o + i]] - sum / k;
        if (v[i].abs() > 0.05) return null; // the wrist moved
      }
      seg[c].add(v);
    }
  }
  (double, double) dft(Float64List v, int f) {
    var re = 0.0, im = 0.0;
    for (var i = 0; i < _cohSeg; i++) {
      re += v[i] * _cohBasis[f][i].$1;
      im -= v[i] * _cohBasis[f][i].$2;
    }
    return (re, im);
  }

  // The breathing rate: the strongest line on any one axis.
  var bestAxis = 0, bestF = 1, best = -1.0;
  for (var c = 0; c < axes.length; c++) {
    for (var f = 1; f < _cohHz.length - 1; f++) {
      var p = 0.0;
      for (final v in seg[c]) {
        final (re, im) = dft(v, f);
        p += re * re + im * im;
      }
      if (p > best) (best, bestAxis, bestF) = (p, c, f);
    }
  }
  // Per segment, the beats: time from its start and Hann-weighted RR.
  final rrSeg = <({List<double> t, List<double> v})>[];
  for (var s = 0; s < _cohSegs; s++) {
    final o = (s * _cohHop).toDouble();
    final t = <double>[], v = <double>[];
    for (var i = 0; i < beats.tSec.length; i++) {
      if (beats.tSec[i] < o || beats.tSec[i] >= o + _cohSeg) continue;
      t.add(beats.tSec[i] - o);
      v.add(beats.rrMs[i]);
    }
    if (t.length < 20) return null;
    final m = mean(v)!;
    for (var i = 0; i < v.length; i++) {
      v[i] = (v[i] - m) * _cohHann(t[i]);
    }
    rrSeg.add((t: t, v: v));
  }
  (double, double) rrDft(({List<double> t, List<double> v}) x, double f) {
    var re = 0.0, im = 0.0;
    for (var i = 0; i < x.t.length; i++) {
      final a = 2 * math.pi * f * x.t[i];
      re += x.v[i] * math.cos(a);
      im -= x.v[i] * math.sin(a);
    }
    return (re, im);
  }

  final breath = _cohHz[bestF];
  var xr = 0.0, xi = 0.0, pr = 0.0, pm = 0.0;
  for (var s = 0; s < _cohSegs; s++) {
    final (re, im) = rrDft(rrSeg[s], breath);
    final (mr, mi) = dft(seg[bestAxis][s], bestF);
    xr += re * mr + im * mi;
    xi += im * mr - re * mi;
    pr += re * re + im * im;
    pm += mr * mr + mi * mi;
  }
  if (pr <= 0 || pm <= 0) return null;

  // A sine of amplitude A at f adds 2A²·sin²(πf·RR) to the mean squared
  // successive difference; the Hann sum over the beats scales |X| back to A/2.
  var h2 = 0.0;
  for (final x in rrSeg) {
    var h = 0.0;
    for (final t in x.t) {
      h += _cohHann(t);
    }
    h2 += h * h;
  }
  final g = math.sin(math.pi * breath * mean(beats.rrMs)! / 1000);
  final coh = (xr * xr + xi * xi) / (pr * pm);
  return (
    coherence: coh,
    msd: coh * 4 * pr / h2 * 2 * g * g,
  );
}

/// White-noise share with the floor read off the LOWEST stretch of the band
/// (5 bins) rather than its median. A slow heart's breathing line is broad and
/// its low-frequency swings reach into the band, so the median sits on signal,
/// not on the floor. The lowest stretch of a noisy curve reads below its mean;
/// 1.1 puts it back, as in [steadyBreathingFrom]. ~1 for pure jitter.
double? troughNoiseShare(NoiseShareSums s,
    {required bool Function() lattice, int minSegments = 20}) {
  if (s.segs < minSegments || s.ssd == 0 || s.wsd == 0 || lattice()) return null;
  if (s.pSum * s.pSum / s.p2Sum < 0.75 * minSegments) return null;
  var low = double.infinity;
  for (var k = kNoiseLoBin; k + 5 <= kNoiseHiBin + 1; k++) {
    low = math.min(low, mean(s.psd.sublist(k, k + 5))!);
  }
  final floor = 1.1 * low / s.segs / _noiseHannSq;
  final vetted = s.wsd / s.wsum, all = s.ssd / s.nd;
  return 1 - (vetted - 2 * floor) / math.max(vetted, all);
}
