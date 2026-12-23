// WORKOUT: critical speed from best efforts.
//
// METHOD: the linear distance-time model d = CS*t + D' (Monod & Scherrer 1965),
// applied to logged training runs as in Smyth & Muniz-Pumares 2020, Med Sci
// Sports Exerc 52(12):2637-2645. CS is the slope (m/s), D' the intercept (m).
//
// HONESTY: training runs are rarely all-out, so the fitted speed is only as
// good as the hardest efforts logged. The gates below (3 distances, 2x duration
// spread, r2 >= 0.90, CS below the shortest effort's speed, D' >= 0, the
// 12.5 m/s ceiling and the 30 s gap) come from no paper. Tier ESTIMATE.

import '../types.dart';
import '../util.dart';

const double _maxHumanMps = 12.5;
const double _maxGapSec = 30;
const int _minDistances = 3;
const double _minDurationRatio = 2;
const double _minR2 = 0.90;

class BestEffort {
  final double distanceM;
  final double timeSec;
  const BestEffort({required this.distanceM, required this.timeSec});
}

class CriticalSpeed {
  final double speedMps;

  /// D': the distance available above critical speed.
  final double dPrimeM;
  final double r2;

  /// Distinct distances in the fit.
  final int efforts;
  const CriticalSpeed({
    required this.speedMps,
    required this.dPrimeM,
    required this.r2,
    required this.efforts,
  });
}

/// Fastest time for each target distance inside ONE activity. [tSec] and
/// [cumDistM] are parallel and non-decreasing; anything else gives no efforts.
///
/// No window crosses a step longer than 30 s (paused or lost GPS) or a step
/// faster than 12.5 m/s. The speed limit applies per step, not to the window
/// average: a short spike averaged into a long window would pass as a fast run.
List<BestEffort> bestEfforts(
  List<double> tSec,
  List<double> cumDistM, {
  List<double> targetsM = const [400, 800, 1000, 1500, 3000, 5000],
}) {
  final n = tSec.length;
  if (n < 2 || cumDistM.length != n) return const [];
  if (!tSec.every((v) => v.isFinite) || !cumDistM.every((v) => v.isFinite)) {
    return const [];
  }
  // Index ranges [from, to] with no broken step inside.
  final segments = <(int, int)>[];
  var from = 0;
  for (var i = 1; i < n; i++) {
    final dt = tSec[i] - tSec[i - 1];
    final dd = cumDistM[i] - cumDistM[i - 1];
    if (dt < 0 || dd < 0) return const [];
    if (dt > _maxGapSec || dd > _maxHumanMps * dt) {
      segments.add((from, i - 1));
      from = i;
    }
  }
  segments.add((from, n - 1));

  final out = <BestEffort>[];
  for (final target in targetsM) {
    if (!target.isFinite || target <= 0) continue;
    var best = double.infinity;
    for (final (a, b) in segments) {
      final time = _fastest(tSec, cumDistM, a, b, target);
      if (time < best) best = time;
    }
    if (best.isFinite) out.add(BestEffort(distanceM: target, timeSec: best));
  }
  return out;
}

/// Fastest [target] metres within samples [a]..[b]; infinity when not covered.
/// Distance is linear between samples, so the fastest window has a sample at
/// one of its two edges: try each sample as the start, then as the end.
double _fastest(
    List<double> t, List<double> d, int a, int b, double target) {
  // Time at distance [x], on the step ending at sample [k].
  double at(double x, int k) =>
      t[k - 1] + (x - d[k - 1]) / (d[k] - d[k - 1]) * (t[k] - t[k - 1]);

  var best = double.infinity;
  var end = a + 1; // first sample at or past the target
  for (var i = a; i <= b; i++) {
    final x = d[i] + target;
    while (end <= b && d[end] < x) {
      end++;
    }
    if (end > b) break;
    final time = at(x, end) - t[i];
    if (time < best) best = time;
  }
  var next = a + 1; // first sample strictly past the window start
  for (var j = a + 1; j <= b; j++) {
    final x = d[j] - target;
    if (x < d[a]) continue;
    while (d[next] <= x) {
      next++;
    }
    final time = t[j] - at(x, next);
    if (time < best) best = time;
  }
  return best;
}

/// Critical speed from [efforts] pooled over any number of activities: keep the
/// fastest effort per distance, then least-squares fit distance on time.
Metric<CriticalSpeed> criticalSpeed(List<BestEffort> efforts) {
  const inputs = ['best_efforts'];
  Metric<CriticalSpeed> absent(String note) =>
      Metric.absent(tier: Tier.estimate, inputs_used: inputs, note: note);

  final fastest = <double, double>{};
  for (final e in efforts) {
    if (!e.distanceM.isFinite || !e.timeSec.isFinite) continue;
    if (e.distanceM <= 0 || e.timeSec <= 0) continue;
    if (e.distanceM > _maxHumanMps * e.timeSec) continue;
    final had = fastest[e.distanceM];
    if (had == null || e.timeSec < had) fastest[e.distanceM] = e.timeSec;
  }
  if (fastest.length < _minDistances) {
    return absent('${fastest.length} distances, need $_minDistances');
  }
  final d = fastest.keys.toList()..sort();
  final t = [for (final x in d) fastest[x]!];
  final sortedT = [...t]..sort();
  if (sortedT.last < _minDurationRatio * sortedT.first) {
    return absent('efforts too close in duration to fit a line');
  }
  final fit = olsFit(d, t)!; // times differ, checked above
  final meanD = mean(d)!;
  var residual = 0.0, total = 0.0;
  for (var i = 0; i < d.length; i++) {
    final r = d[i] - (fit.slope * t[i] + fit.intercept);
    residual += r * r;
    total += (d[i] - meanD) * (d[i] - meanD);
  }
  final r2 = 1 - residual / total;
  if (!(r2 >= _minR2)) {
    return absent('efforts do not fit a line (r2 ${r2.toStringAsFixed(2)})');
  }
  if (fit.slope <= 0 || fit.slope >= d.first / t.first || fit.intercept < 0) {
    return absent('fit is not physically plausible');
  }
  return Metric(
    value: CriticalSpeed(
      speedMps: fit.slope,
      dPrimeM: fit.intercept,
      r2: r2,
      efforts: d.length,
    ),
    confidence: 0.4,
    tier: Tier.estimate,
    inputs_used: inputs,
    note: 'fitted to the fastest logged efforts, which may not be all-out',
  );
}
