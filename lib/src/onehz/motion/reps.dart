// MOTION — strength-set rep counting from wrist accelerometer. ESTIMATE.
//
// Tuned on ONE person and ONE exercise (dumbbell hammer curls) so far. Treat
// the count as a suggestion the user can correct, never as a measurement.
//
// What it needs: a forearm that swings on every rep (curls, elbow extensions),
// the band on the working arm, and at least 3 reps of a roughly steady tempo
// (about 1–10 s per rep; a set of only 3 needs about 1.2 s each).
//
// What it cannot do: count movements where the forearm keeps its angle to
// gravity (presses, squats, rows), tell which exercise is being done, or tell
// a rep from any other regular swing of the wrist.
//
// Method: low-pass each axis so what is left is mostly the gravity direction,
// find stretches where it keeps changing, project each onto its principal
// axis, take the rep period from the autocorrelation and count peaks. Only the
// gravity DIRECTION is used, so band orientation does not matter.
//
// Pure: dart:math only. No I/O, no clock, no randomness.

import 'dart:math' as math;

/// One detected set: where it is in the input and when each rep peaked.
class RepSet {
  final double startS, endS;
  final List<double> repTimesS;
  const RepSet(this.startS, this.endS, this.repTimesS);
  int get reps => repTimesS.length;
}

const double _smoothS = 0.4; // low-pass window
const double _activeWindowS = 2.0; // rolling std window
const double _activeStdG = 0.08; // above this the tilt is "changing"
const double _mergeGapS = 4.0; // shorter pauses stay inside the set
const double _minBoutS = 4.0; // [_minReps] quick reps and the window's edges
const double _padS = 2.0; // rest either side, so edge reps have a valley
const double _minPeriodS = 0.8, _maxPeriodS = 10.0;
const double _minPeriodicity = 0.2; // autocorrelation at the rep lag
const double _minSwingG = 0.4; // p95 - p5 of the principal signal
const double _minProminence = 0.35; // fraction of the swing
const double _minPeakGap = 0.6; // fraction of the rep period
const int _minReps = 3;

/// Finds sets of repeated arm swings in wrist accelerometer data (units g).
/// Unusable input (too short, mismatched, non-finite) returns no sets.
List<RepSet> countRepSets(
  List<double> ax,
  List<double> ay,
  List<double> az, {
  required double hz,
}) {
  final n0 = ax.length;
  if (!(hz > 0) || !hz.isFinite || ay.length != n0 || az.length != n0) {
    return const [];
  }
  if (n0 < _minBoutS * hz) return const [];
  for (final axis in [ax, ay, az]) {
    if (axis.any((v) => !v.isFinite)) return const [];
  }

  // Decimate to about 25 Hz (block average); reps are under 1 per second.
  final step = math.max(1, (hz / 25).round());
  final fs = hz / step;
  final smooth = [
    for (final axis in [ax, ay, az])
      _movingAverage(_decimate(axis, step), (_smoothS * fs).round()),
  ];
  final n = smooth[0].length;

  // Rolling standard deviation of the 3-axis tilt signal.
  final half = (_activeWindowS * fs / 2).round();
  final active = List<bool>.filled(n, false);
  for (var i = 0; i < n; i++) {
    final lo = math.max(0, i - half), hi = math.min(n, i + half + 1);
    var v = 0.0;
    for (final a in smooth) {
      var sum = 0.0, sq = 0.0;
      for (var k = lo; k < hi; k++) {
        sum += a[k];
        sq += a[k] * a[k];
      }
      final mean = sum / (hi - lo);
      v += math.max(0, sq / (hi - lo) - mean * mean);
    }
    active[i] = math.sqrt(v) > _activeStdG;
  }

  // Active stretches, short pauses merged.
  final bouts = <List<int>>[]; // [first, last] inclusive
  for (var i = 0; i < n; i++) {
    if (!active[i]) continue;
    if (bouts.isNotEmpty && i - bouts.last[1] <= _mergeGapS * fs) {
      bouts.last[1] = i;
    } else {
      bouts.add([i, i]);
    }
  }

  final sets = <RepSet>[];
  for (final b in bouts) {
    if (b[1] - b[0] < _minBoutS * fs) continue;
    final set = _countBout(smooth, fs, b[0], b[1]);
    if (set != null) sets.add(set);
  }
  return sets;
}

/// Counts one active stretch [first]..[last]; null when it is not a set.
RepSet? _countBout(List<List<double>> axes, double fs, int first, int last) {
  final pad = (_padS * fs).round();
  final lo = math.max(0, first - pad);
  final hi = math.min(axes[0].length - 1, last + pad);
  final len = hi - lo + 1;

  // Principal direction of variation over the active part (power iteration).
  final mean = [
    for (final a in axes)
      a.sublist(first, last + 1).reduce((s, v) => s + v) / (last - first + 1),
  ];
  final cov = List.generate(3, (_) => List<double>.filled(3, 0));
  for (var i = first; i <= last; i++) {
    for (var r = 0; r < 3; r++) {
      for (var c = 0; c < 3; c++) {
        cov[r][c] += (axes[r][i] - mean[r]) * (axes[c][i] - mean[c]);
      }
    }
  }
  final v = principalAxis(cov);
  if (v == null) return null;
  final s = List<double>.generate(
    len,
    (i) =>
        (axes[0][lo + i] - mean[0]) * v[0] +
        (axes[1][lo + i] - mean[1]) * v[1] +
        (axes[2][lo + i] - mean[2]) * v[2],
  );

  final sorted = s.sublist(first - lo, last - lo + 1)..sort();
  final p5 = sorted[(sorted.length * 0.05).floor()];
  final p95 = sorted[(sorted.length * 0.95).floor()];
  final swing = p95 - p5;
  if (swing < _minSwingG) return null;

  // Orient so the rest position (the padding) is the LOW side: a peak is then
  // the far end of one rep.
  final rest = [
    ...s.sublist(0, first - lo),
    ...s.sublist(last - lo + 1),
    s.first,
    s.last,
  ]..sort();
  if (rest[rest.length ~/ 2] > (p5 + p95) / 2) {
    for (var i = 0; i < len; i++) {
      s[i] = -s[i];
    }
  }

  final period = _period(s.sublist(first - lo, last - lo + 1), fs);
  if (period == null) return null;

  // Prominent local maxima, tallest first, no closer than 0.6 of a period.
  final candidates = <int>[
    for (var i = 1; i < len - 1; i++)
      if (s[i] > s[i - 1] &&
          s[i] >= s[i + 1] &&
          _prominence(s, i) >= _minProminence * swing)
        i,
  ]..sort((a, b) => s[b].compareTo(s[a]));
  final peaks = <int>[];
  for (final i in candidates) {
    if (peaks.every((p) => (p - i).abs() >= _minPeakGap * period)) peaks.add(i);
  }
  if (peaks.length < _minReps) return null;
  peaks.sort();
  return RepSet(
    first / fs,
    last / fs,
    [for (final p in peaks) (lo + p) / fs],
  );
}

/// Unit eigenvector of the largest eigenvalue of a 3x3 covariance matrix, null
/// when it is all zero. Power iteration from each axis in turn: one start can
/// sit exactly on a smaller eigenvector, all three cannot.
List<double>? principalAxis(List<List<double>> m) {
  List<double>? best;
  var bestGain = 0.0;
  for (var axis = 0; axis < 3; axis++) {
    var v = [for (var r = 0; r < 3; r++) r == axis ? 1.0 : 0.0];
    var gain = 0.0;
    for (var it = 0; it < 30; it++) {
      final w = [
        for (var r = 0; r < 3; r++)
          m[r][0] * v[0] + m[r][1] * v[1] + m[r][2] * v[2],
      ];
      gain = math.sqrt(w[0] * w[0] + w[1] * w[1] + w[2] * w[2]);
      if (gain == 0) break;
      v = [for (final x in w) x / gain];
    }
    if (gain > bestGain) {
      bestGain = gain;
      best = v;
    }
  }
  return best;
}

/// Rep period in samples from the autocorrelation; null when nothing repeats.
/// Takes the SHORTEST strong lag so two reps are not read as one.
int? _period(List<double> x, double fs) {
  final n = x.length;
  final mean = x.reduce((a, b) => a + b) / n;
  var energy = 0.0;
  for (final v in x) {
    energy += (v - mean) * (v - mean);
  }
  if (energy == 0) return null;
  final minLag = math.max(1, (_minPeriodS * fs).round());
  final maxLag = math.min((_maxPeriodS * fs).round(), n ~/ 2);
  if (maxLag <= minLag) return null;
  final r = List<double>.filled(maxLag + 2, 0);
  for (var lag = minLag - 1; lag <= maxLag + 1 && lag < n; lag++) {
    var sum = 0.0;
    for (var i = lag; i < n; i++) {
      sum += (x[i] - mean) * (x[i - lag] - mean);
    }
    r[lag] = sum / energy;
  }
  final maxima = [
    for (var l = minLag; l <= maxLag; l++)
      if (r[l] > r[l - 1] && r[l] >= r[l + 1]) l,
  ];
  if (maxima.isEmpty) return null;
  final best = maxima.map((l) => r[l]).reduce(math.max);
  if (best < _minPeriodicity) return null;
  return maxima.firstWhere((l) => r[l] >= 0.7 * best);
}

/// Height of the peak at [i] above the higher of its two surrounding valleys.
double _prominence(List<double> s, int i) {
  var left = s[i], right = s[i];
  for (var k = i - 1; k >= 0 && s[k] <= s[i]; k--) {
    if (s[k] < left) left = s[k];
  }
  for (var k = i + 1; k < s.length && s[k] <= s[i]; k++) {
    if (s[k] < right) right = s[k];
  }
  return s[i] - math.max(left, right);
}

List<double> _decimate(List<double> x, int step) => [
      for (var i = 0; i + step <= x.length; i += step)
        x.sublist(i, i + step).reduce((a, b) => a + b) / step,
    ];

/// Centred moving average; the window shrinks at the ends so no edge is lost.
List<double> _movingAverage(List<double> x, int window) {
  final half = window ~/ 2;
  return List<double>.generate(x.length, (i) {
    final lo = math.max(0, i - half), hi = math.min(x.length, i + half + 1);
    var sum = 0.0;
    for (var k = lo; k < hi; k++) {
      sum += x[k];
    }
    return sum / (hi - lo);
  });
}
