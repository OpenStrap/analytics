// CLINICAL — daytime stress: where a still, awake 5 minutes of HRV sits against
// the same person's own recent days. Stressed / steady / calm, no 0-100 score.
//
// RMSSD is the short-term vagal HRV index (Task Force of ESC/NASPE 1996) and it
// falls under acute stress (Kim et al. 2018, Psychiatry Investig 15:235-245).
// On a wrist by day the plain RMSSD is not usable as it is: a 5-min window holds
// a few dozen broken-up beat pairs and the beat-timing error is as large as the
// variability. So:
//
//   1. Per block, D1 = mean (rr[i]-rr[i-1])^2 and D2 = the same over lags 2-4.
//      Timing error of variance J adds 6J to D1 (interval = difference of two
//      beat times, each pair shares one) and 4J to D2. True variability V adds
//      V and rho*V. Two equations separate V from J.
//   2. ln sqrt(V) = centre + x, centre = the person's usual level moved by the
//      block's beat interval, and x drifts slowly. A probability table over x is
//      carried forward block to block (the forward pass of a hidden Markov
//      model, Rabiner 1989), so each reading uses only that block and earlier.
//   3. z = (ln HRV - own normal) / own usual swing. Below -1 stressed, above +1
//      calm, steady between.
//
// ESTIMATE. The constants below were fitted on SIMULATED recordings with a known
// HRV, and the limits in step 3 are a choice, not a clinical cut. This reads the
// body, not the mind: coffee, illness, heat or excitement look the same. Someone
// stressed for weeks has that as their normal and will read steady.

import 'dart:math' as math;
import 'dart:typed_data';

import '../types.dart';
import '../util.dart';

/// Length of one block, seconds.
const int daytimeBlockSec = 300;

/// Days with at least one readable block needed before anything is reported.
const int daytimeStressMinDays = 7;

/// Beat pairs a block needs before it gets a reading.
const int daytimeStressMinPairs = 8;

// Step 2 constants, fitted on simulated recordings (true HRV known).
const double _jitterVar = 53.25; // typical beat-timing error variance, ms^2
const double _jitterSpread = 1.023; // its spread between blocks (log sd)
const double _rho = 2.362; // true lag 2-4 variability / lag 1
const double _noise1 = 2.064; // sampling noise of ln D1, times sqrt(pairs)
const double _noise2 = 2.995; // same for ln D2
const double _link = 0.7839; // correlation between the two
const double _floor = 8.487e-4; // chance a block is simply odd
const double _keep = 0.9551; // pull back to the usual level per block
const double _step = 0.09825; // drift per block
const double _mix = -0.6203; // usual variance = D2 + mix * D1
const double _level = -0.2364; // usual level: offset
const double _slope = 1.014; // usual level: slope
const double _heart = 0.9531; // ln HRV per ln beat interval
const double _minErr = 0.0372; // smallest relative error
const double _errGain = 0.9052; // belief variance to error variance

// Step 3: steady is within one usual swing, the dial is full at 2.5.
const double _fullAt = 2.5;

const int _nx = 57;
final Float64List _x =
    Float64List.fromList([for (var i = 0; i < _nx; i++) -1.4 + 0.05 * i]);
final List<double> _jitter = [
  for (var i = 0; i < 9; i++)
    _jitterVar * math.exp(_jitterSpread * (-2 + 0.5 * i))
];
final List<double> _jitterW = _normalized(
    [for (var i = 0; i < 9; i++) math.exp(-math.pow(-2 + 0.5 * i, 2) / 2)]);

/// `_drift[old]` = where x goes in one block.
final List<Float64List> _drift = [
  for (var o = 0; o < _nx; o++)
    _normalized([
      for (var n = 0; n < _nx; n++)
        math.exp(-0.5 * math.pow((_x[n] - _keep * _x[o]) / _step, 2))
    ])
];
final Float64List _start = _normalized([
  for (final v in _x)
    math.exp(-0.5 * math.pow(v / _step, 2) * (1 - _keep * _keep))
]);

Float64List _normalized(List<double> w) {
  final s = w.fold(0.0, (a, b) => a + b);
  return Float64List.fromList([for (final v in w) v / s]);
}

/// Beat sums of one 5-min block. Small enough to store per day, so the history
/// does not need the beats kept.
class DaytimeBeatBlock {
  /// Block start, unix seconds, a multiple of [daytimeBlockSec].
  final int startSec;

  /// Sum of squared beat-to-beat differences (ms^2) and how many.
  final double sumSq1;
  final int pairs1;

  /// The same over lags 2-4.
  final double sumSq2;
  final int pairs2;

  /// Mean interval of the clean beats, ms.
  final double meanRrMs;

  const DaytimeBeatBlock({
    required this.startSec,
    required this.sumSq1,
    required this.pairs1,
    required this.sumSq2,
    required this.pairs2,
    required this.meanRrMs,
  });

  Map<String, dynamic> toJson() => {
        't': startSec,
        's1': sumSq1,
        'n1': pairs1,
        's2': sumSq2,
        'n2': pairs2,
        'rr': round6(meanRrMs),
      };

  factory DaytimeBeatBlock.fromJson(Map<String, dynamic> j) =>
      DaytimeBeatBlock(
        startSec: (j['t'] as num).toInt(),
        sumSq1: (j['s1'] as num).toDouble(),
        pairs1: (j['n1'] as num).toInt(),
        sumSq2: (j['s2'] as num).toDouble(),
        pairs2: (j['n2'] as num).toInt(),
        meanRrMs: (j['rr'] as num).toDouble(),
      );
}

enum DaytimeStressLevel { stressed, steady, calm }

class DaytimeStressReading {
  final int startSec;
  final DaytimeStressLevel level;

  /// -1 fully stressed .. +1 fully calm. Steady is within +-0.4.
  final double position;

  /// Estimated RMSSD with the timing error taken out, ms.
  final double rmssdMs;

  /// Probability of [level] given the error of the estimate, 0..1. Low when that
  /// error is wider than the person's own steady band.
  final double confidence;

  const DaytimeStressReading({
    required this.startSec,
    required this.level,
    required this.position,
    required this.rmssdMs,
    required this.confidence,
  });

  Map<String, dynamic> toJson() => {
        't': startSec,
        'level': level.name,
        'position': round6(position),
        'rmssd_ms': round6(rmssdMs),
        'confidence': round6(confidence),
      };
}

/// Beat sums per 5-min block. Pass ONLY beats from seconds that were awake,
/// wrist-still and outside workouts: this function cannot tell, and walking
/// reads as low HRV. [rrTsMs] is each beat's own time, ascending.
List<DaytimeBeatBlock> daytimeBeatBlocks(
    List<double> rrMs, List<double> rrTsMs) {
  if (rrMs.length != rrTsMs.length) {
    throw ArgumentError('rrMs and rrTsMs differ in length');
  }
  final out = <DaytimeBeatBlock>[];
  int blockOf(int i) => (rrTsMs[i] / (daytimeBlockSec * 1000)).floor();
  for (var lo = 0, hi = 0; lo < rrMs.length; lo = hi) {
    final block = blockOf(lo);
    while (hi < rrMs.length && blockOf(hi) == block) {
      hi++;
    }
    var s1 = 0.0, s2 = 0.0, sum = 0.0;
    var n1 = 0, n2 = 0, clean = 0;
    final ok = List<bool>.filled(hi - lo, false);
    var runStart = lo; // first beat of the unbroken run that beat i is in
    for (var i = lo; i < hi; i++) {
      final r = rrMs[i];
      final med =
          median(rrMs.sublist(math.max(lo, i - 5), math.min(hi, i + 6)))!;
      // Neighbours in time, not just in the list (half-beat slack).
      if (i > lo && !(rrTsMs[i] - rrTsMs[i - 1] <= 1.5 * r)) runStart = i;
      if (!(r >= 300 && r <= 2000) || (r / med - 1).abs() > 0.17) continue;
      ok[i - lo] = true;
      clean++;
      sum += r;
      for (var lag = 1; lag <= 4 && i - lag >= runStart; lag++) {
        if (!ok[i - lag - lo]) continue;
        final d = r - rrMs[i - lag];
        if (lag == 1) {
          s1 += d * d;
          n1++;
        } else {
          s2 += d * d;
          n2++;
        }
      }
    }
    if (clean == 0) continue;
    out.add(DaytimeBeatBlock(
      startSec: block * daytimeBlockSec,
      sumSq1: s1,
      pairs1: n1,
      sumSq2: s2,
      pairs2: n2,
      meanRrMs: sum / clean,
    ));
  }
  return out;
}

/// One reading per readable block of [today], against the person's own
/// [baselineDays]: one list per earlier day, oldest first. The last 14 READABLE
/// ones are used, so the caller decides how old a day may be by what it passes.
///
/// The baseline must come from the SAME device family as [today]: two straps
/// read different HRV on one wrist, and that offset would show up as a state.
/// Absent with `need_baseline` below [daytimeStressMinDays] readable days.
Metric<List<DaytimeStressReading>> daytimeStress({
  required List<List<DaytimeBeatBlock>> baselineDays,
  required List<DaytimeBeatBlock> today,
}) {
  const inputs = ['rr', 'accel'];
  Metric<List<DaytimeStressReading>> absent(String note) =>
      Metric.absent(tier: Tier.estimate, inputs_used: inputs, note: note);
  bool readable(DaytimeBeatBlock b) => b.pairs1 >= daytimeStressMinPairs;

  final usable = [
    for (final d in baselineDays)
      if (d.any(readable)) d
  ];
  final days =
      usable.length > 14 ? usable.sublist(usable.length - 14) : usable;
  if (days.length < daytimeStressMinDays) {
    return absent(
        needBaselineNote(have: days.length, need: daytimeStressMinDays));
  }
  if (!today.any(readable)) return absent('no still, awake beats today');

  var s1 = 0.0, s2 = 0.0;
  var n1 = 0, n2 = 0;
  final rr = <double>[];
  for (final b in days.expand((d) => d).where(readable)) {
    s1 += b.sumSq1;
    n1 += b.pairs1;
    s2 += b.sumSq2;
    n2 += b.pairs2;
    rr.add(b.meanRrMs);
  }
  if (n2 == 0) return absent('beats too broken up to read');
  final usualVar = math.max(s2 / n2 + _mix * s1 / n1, 30.0);
  final usual = _level + _slope * 0.5 * math.log(usualVar);
  final usualRr = median(rr)!;

  final dayMedians = <double>[];
  final all = <double>[];
  for (final d in days) {
    final m = [
      for (final e in _estimate(d, usual, usualRr))
        if (readable(e.block)) e.mean
    ];
    dayMedians.add(median(m)!);
    all.addAll(m);
  }
  final normal = median(dayMedians)!;
  final swing = (percentile(all, 75)! - percentile(all, 25)!) / 1.349;
  if (!(swing > 0)) return absent('no spread in the baseline');

  final out = <DaytimeStressReading>[];
  for (final e in _estimate(today, usual, usualRr)) {
    if (!readable(e.block)) continue;
    final pStress = _below((normal - swing - e.mean) / e.sd);
    final pCalm = _below((e.mean - normal - swing) / e.sd);
    final pSteady = 1 - pStress - pCalm;
    final position =
        ((e.mean - normal) / (_fullAt * swing)).clamp(-1.0, 1.0).toDouble();
    final (level, p) = position < -1 / _fullAt
        ? (DaytimeStressLevel.stressed, pStress)
        : position > 1 / _fullAt
            ? (DaytimeStressLevel.calm, pCalm)
            : (DaytimeStressLevel.steady, pSteady);
    out.add(DaytimeStressReading(
      startSec: e.block.startSec,
      level: level,
      position: position,
      rmssdMs: math.exp(e.mean),
      confidence: p,
    ));
  }
  return Metric(
    value: out,
    confidence: mean([for (final r in out) r.confidence])!
        .clamp(0.0, 0.7)
        .toDouble(),
    tier: Tier.estimate,
    inputs_used: inputs,
    note: 'daytime HRV against your own last ${days.length} days; '
        'a body signal, not a mood',
  );
}

/// P(standard normal < z).
double _below(double z) {
  final tail = normalTwoSidedP(z) / 2;
  return z > 0 ? 1 - tail : tail;
}

/// Forward pass over one day's blocks: ln HRV and its error for each.
List<({DaytimeBeatBlock block, double mean, double sd})> _estimate(
    List<DaytimeBeatBlock> blocks, double usual, double usualRr) {
  final out = <({DaytimeBeatBlock block, double mean, double sd})>[];
  var belief = _start;
  int? prev;
  for (final b in blocks) {
    // Blocks with no beats still let x drift back to the usual level; after
    // 60 of them (5 h) nothing of the old belief is left.
    final gap = prev == null ? 1 : (b.startSec - prev) ~/ daytimeBlockSec;
    if (gap < 1) throw ArgumentError('blocks must be ascending');
    if (!(b.meanRrMs > 0 && b.sumSq1 >= 0 && b.sumSq2 >= 0) ||
        b.pairs1 < 0 ||
        b.pairs2 < 0 ||
        !(b.meanRrMs + b.sumSq1 + b.sumSq2).isFinite) {
      throw ArgumentError('not a beat block: ${b.toJson()}');
    }
    for (var g = math.min(gap, 60); g > 0; g--) {
      final next = Float64List(_nx);
      for (var o = 0; o < _nx; o++) {
        final w = belief[o], row = _drift[o];
        for (var n = 0; n < _nx; n++) {
          next[n] += w * row[n];
        }
      }
      belief = next;
    }
    prev = b.startSec;

    final centre = usual + _heart * math.log(b.meanRrMs / usualRr);
    if (b.pairs1 >= 2) {
      final d1 = math.log((b.sumSq1 + 50) / (b.pairs1 + 0.5) + 1);
      final d2 = math.log((b.sumSq2 + 50) / (b.pairs2 + 0.5) + 1);
      final w1 = math.sqrt(b.pairs1) / _noise1;
      final w2 = math.sqrt(b.pairs2 / 3) / _noise2;
      for (var i = 0; i < _nx; i++) {
        final v = math.exp(2 * (centre + _x[i]));
        var fit = 0.0;
        for (var j = 0; j < 9; j++) {
          final e1 = (d1 - math.log(v + 6 * _jitter[j])) * w1;
          final e2 = (d2 - math.log(_rho * v + 4 * _jitter[j])) * w2;
          fit += _jitterW[j] *
              math.exp(-0.5 *
                  (e1 * e1 - 2 * _link * e1 * e2 + e2 * e2) /
                  // no lag 2-4 pairs: D1 stands alone, nothing to correlate with
                  (b.pairs2 > 0 ? 1 - _link * _link : 1));
        }
        belief[i] *= fit + _floor;
      }
    }
    var total = 0.0, m = 0.0, sq = 0.0;
    for (var i = 0; i < _nx; i++) {
      total += belief[i];
      m += belief[i] * _x[i];
      sq += belief[i] * _x[i] * _x[i];
    }
    for (var i = 0; i < _nx; i++) {
      belief[i] /= total;
    }
    m /= total;
    final variance = math.max(sq / total - m * m, 1e-6);
    out.add((
      block: b,
      mean: centre + m,
      sd: math.sqrt(_minErr * _minErr + _errGain * variance),
    ));
  }
  return out;
}
