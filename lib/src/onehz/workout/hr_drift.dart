// WORKOUT: heart-rate drift across a steady effort, first half vs second half.
//
// METHOD: cardiovascular drift, the slow rise in heart rate during prolonged
// steady exercise (Coyle & Gonzalez-Alonso 2001, Exerc Sport Sci Rev
// 29(2):88-92). Comparing half means is the usual field measure of it.
//
// HONESTY: no pace or power goes in, so a run that speeds up reads as drift;
// the caller picks steady efforts. The gates below (100 bpm mean, 15% cool-down
// cut off a level held for 10 minutes, 3-minute bursts, 20 minutes,
// 80% coverage per half and window, 10-minute warm-up) come from no paper. Tier ESTIMATE.

import 'dart:math' as math;

import '../types.dart';
import '../util.dart';

const double _minHr = 30;
const double _maxHr = 230;
const int _minMinutes = 20;
const double _minCoverage = 0.8;
const double _minMeanBpm = 100;
const double _coolDownBelowLevel = 0.15;
const int _heldMinutes = 10;
const int _burstMinutes = 3;

class HrDrift {
  /// (second half - first half) / first half * 100. Positive: HR rose.
  final double pct;
  final double firstHalfBpm;
  final double secondHalfBpm;

  /// Usable minutes across both halves.
  final int minutesUsed;
  const HrDrift({
    required this.pct,
    required this.firstHalfBpm,
    required this.secondHalfBpm,
    required this.minutesUsed,
  });
}

/// Heart-rate drift over [hrPerMinute] (one slot per elapsed minute) after
/// [skipWarmupMin] minutes of warm-up and with a trailing cool-down cut off.
/// With an odd number of minutes the middle one is in neither half.
Metric<HrDrift> hrDriftPct(List<double?> hrPerMinute,
    {int skipWarmupMin = 10}) {
  const inputs = ['workout_hr'];
  Metric<HrDrift> absent(String note) =>
      Metric.absent(tier: Tier.estimate, inputs_used: inputs, note: note);
  List<double> valid(Iterable<double?> xs) => [
        for (final x in xs)
          if (x != null && x >= _minHr && x <= _maxHr) x,
      ];

  final rest = hrPerMinute.skip(skipWarmupMin < 0 ? 0 : skipWarmupMin).toList();
  final all = valid(rest);
  const tooShort = 'under $_minMinutes minutes of heart rate after the '
      'warm-up and cool-down';
  if (all.length < _minMinutes) return absent(tooShort);

  // Walk back over the cool-down. Missing minutes inside it go with it; missing
  // minutes after the effort itself stay and count against coverage.
  // The level is the highest one held for [_heldMinutes], so neither an easier
  // start nor a long cool-down can set it.
  // Windows are elapsed minutes: readings far apart are not one effort.
  double held(int minutes) {
    var best = 0.0;
    for (var i = 0; i + minutes <= rest.length; i++) {
      final w = valid(rest.getRange(i, i + minutes));
      if (w.length >= _minCoverage * minutes) best = math.max(best, median(w)!);
    }
    return best;
  }

  final level = held(_heldMinutes);
  if (level == 0) return absent('too many minutes without heart rate');
  // A few harder minutes above that level: the long part is a cool-down, or the
  // effort was never steady. Neither has a drift to report.
  if (level < held(_burstMinutes) * (1 - _coolDownBelowLevel)) {
    return absent('no steady effort to compare');
  }
  final floor = level * (1 - _coolDownBelowLevel);
  var n = rest.length;
  for (var i = rest.length - 1; i >= 0; i--) {
    final hr = valid([rest[i]]);
    if (hr.isEmpty) continue;
    if (hr.first >= floor) break;
    n = i;
  }
  final effort = valid(rest.take(n));
  if (effort.length < _minMinutes) return absent(tooShort);
  if (mean(effort)! < _minMeanBpm) {
    return absent('mean heart rate under ${_minMeanBpm.round()} bpm');
  }

  final half = n ~/ 2;
  final first = valid(rest.take(half));
  final second = valid(rest.getRange(n - half, n));
  if (first.length < _minCoverage * half ||
      second.length < _minCoverage * half) {
    return absent('too many minutes without heart rate in one half');
  }
  final a = mean(first)!;
  final b = mean(second)!;
  return Metric(
    value: HrDrift(
      pct: (b - a) / a * 100,
      firstHalfBpm: a,
      secondHalfBpm: b,
      minutesUsed: first.length + second.length,
    ),
    confidence: 0.4,
    tier: Tier.estimate,
    inputs_used: inputs,
    note: 'heart rate only; assumes a steady pace',
  );
}
