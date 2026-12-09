// CLINICAL — a standing VO2max figure and a fitness age.
//
// STANDING VO2MAX. `vo2maxSubmaxEstimate` (vo2max.dart) rates ONE steady
// bout, and one wrist-HR bout is noisy. The standing figure is the MEDIAN of
// the newest few of those estimates inside a recent window: robust to one bad
// bout, and it abstains until enough real bouts exist. It is never built from
// resting HR (that was deleted for being a rescaled resting HR, see vo2max.dart).
// The count and window below are this project's own choices, not published
// constants: ESTIMATE tier, to be tuned against real users' runs.
//
// FITNESS AGE. The age at which the average healthy person of the same sex has
// the wearer's VO2max. It is a lookup against measured reference data, not a
// biological-age clock: it says nothing about anything but aerobic fitness.
//
//   Loe H, Rognmo O, Saltin B, Wisloff U. Aerobic capacity reference data in
//   3816 healthy men and women 20-90 years. PLoS ONE 8(5):e64319 (2013).
//   HUNT 3 Fitness Study, Norway, treadmill-measured VO2max, mean mL/kg/min by
//   decade (Table 2):
//
//        20-29  30-39  40-49  50-59  60-69  70+
//   men   54.4   49.1   47.2   42.6   39.2  35.3
//   women 43.0   40.0   38.4   34.4   31.1  28.3
//
// Each decade's mean is placed at its midpoint age (24.5 ... 64.5) and the
// 70+ group at 74.5 (the paper's open-ended group has no midpoint; this is an
// assumption). The fitness age is read off the line between neighbouring
// decades, and clamped to 24.5 / 74.5 with a note beyond them.
//
// HONESTY: the cohort is a Norwegian, healthy, treadmill-tested population and
// the wearer's number is a wrist-HR estimate, so the age is indicative only.

import 'dart:math' as math;

import '../types.dart';
import '../util.dart';

/// Fewest qualifying run estimates a standing VO2max is built from.
const int vo2maxStandingMinEstimates = 3;

/// Most recent estimates used (newest first, after the window cut).
const int vo2maxStandingMaxEstimates = 5;

/// Estimates older than this many days are ignored.
const int vo2maxStandingWindowDays = 90;

/// Confidence ceiling: the inputs are ESTIMATE-tier wrist estimates.
const double vo2maxStandingConfidence = 0.5;

class Vo2maxStanding {
  final double vo2max; // mL/kg/min, median of [n] estimates
  final int n;
  final int newestTsSec;
  const Vo2maxStanding({
    required this.vo2max,
    required this.n,
    required this.newestTsSec,
  });
  Map<String, dynamic> toJson() => {
        'vo2max': round6(vo2max),
        'n': n,
        'newest_ts_sec': newestTsSec,
      };
}

/// Median of the newest [vo2maxStandingMaxEstimates] per-bout estimates within
/// [vo2maxStandingWindowDays] of [nowSec]. [estimates] are `(tsSec, vo2max)`
/// pairs from `vo2maxSubmaxEstimate`; non-finite or non-positive values and
/// future timestamps are ignored.
Metric<Vo2maxStanding> vo2maxStanding(
  List<({int tsSec, double vo2max})> estimates, {
  required int nowSec,
}) {
  const inputs = ['workout_vo2max_estimates'];
  final cutoff = nowSec - vo2maxStandingWindowDays * 86400;
  final usable = [
    for (final e in estimates)
      if (e.vo2max.isFinite &&
          e.vo2max > 0 &&
          e.tsSec >= cutoff &&
          e.tsSec <= nowSec)
        e
  ]..sort((a, b) => b.tsSec.compareTo(a.tsSec));
  final used = usable.take(vo2maxStandingMaxEstimates).toList();
  if (used.length < vo2maxStandingMinEstimates) {
    return Metric<Vo2maxStanding>.absent(
      tier: Tier.estimate,
      inputs_used: inputs,
      note: 'need_estimates:have=${used.length},'
          'need=$vo2maxStandingMinEstimates',
    );
  }
  final v = used.map((e) => e.vo2max).toList()..sort();
  final mid = v.length ~/ 2;
  final median = v.length.isOdd ? v[mid] : (v[mid - 1] + v[mid]) / 2;
  return Metric<Vo2maxStanding>(
    value: Vo2maxStanding(
      vo2max: median,
      n: used.length,
      newestTsSec: used.first.tsSec,
    ),
    confidence: vo2maxStandingConfidence,
    tier: Tier.estimate,
    inputs_used: inputs,
    note: 'median of the newest ${used.length} run estimates in '
        '$vo2maxStandingWindowDays days',
  );
}

// Decade-midpoint ages and the HUNT 3 mean VO2max at each (see header).
const List<double> _normAges = [24.5, 34.5, 44.5, 54.5, 64.5, 74.5];
const List<double> _normMen = [54.4, 49.1, 47.2, 42.6, 39.2, 35.3];
const List<double> _normWomen = [43.0, 40.0, 38.4, 34.4, 31.1, 28.3];

class FitnessAge {
  final double ageYears;

  /// True when the VO2max sits beyond the table: the age is then the table's
  /// edge, not a measurement.
  final bool clamped;
  const FitnessAge({required this.ageYears, required this.clamped});
  Map<String, dynamic> toJson() =>
      {'age_years': round6(ageYears), 'clamped': clamped};
}

/// Fitness age from a VO2max (mL/kg/min) and sex (`'m'` or `'f'`).
/// [vo2maxConfidence] is the confidence of the VO2max it came from; the result
/// never exceeds it or [vo2maxStandingConfidence].
Metric<FitnessAge> fitnessAge({
  required double vo2max,
  required String? sex,
  double vo2maxConfidence = vo2maxStandingConfidence,
}) {
  const inputs = ['vo2max_standing', 'sex'];
  final norm = switch (sex) {
    'm' => _normMen,
    'f' => _normWomen,
    _ => null,
  };
  if (norm == null) {
    return const Metric<FitnessAge>.absent(
      tier: Tier.estimate,
      inputs_used: inputs,
      note: 'the reference data is split by sex; set it in the profile',
    );
  }
  if (!vo2max.isFinite || vo2max <= 0) {
    return const Metric<FitnessAge>.absent(
      tier: Tier.estimate,
      inputs_used: inputs,
      note: 'no usable VO2max',
    );
  }
  double age;
  var clamped = false;
  if (vo2max >= norm.first) {
    age = _normAges.first;
    clamped = vo2max > norm.first;
  } else if (vo2max <= norm.last) {
    age = _normAges.last;
    clamped = vo2max < norm.last;
  } else {
    age = _normAges.last;
    for (var i = 0; i < norm.length - 1; i++) {
      if (vo2max <= norm[i] && vo2max >= norm[i + 1]) {
        final t = (norm[i] - vo2max) / (norm[i] - norm[i + 1]);
        age = _normAges[i] + t * (_normAges[i + 1] - _normAges[i]);
        break;
      }
    }
  }
  return Metric<FitnessAge>(
    value: FitnessAge(ageYears: age, clamped: clamped),
    confidence: math.min(vo2maxConfidence, vo2maxStandingConfidence),
    tier: Tier.estimate,
    inputs_used: inputs,
    note: 'age whose healthy-population mean VO2max equals this one '
        '(HUNT 3, Loe 2013); fitness only, not biological age',
  );
}
