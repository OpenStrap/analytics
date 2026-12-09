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
// FITNESS AGE. The VO2max-based age: your age, moved by how far your VO2max sits
// from the average for your age and sex, at the rate that gap changes
// all-cause mortality risk. It is a risk-equivalent age for ONE factor, not a
// biological-age clock, and it moves a few years either side of your real age,
// not decades. (Reading the age off a table of average VO2max by age instead
// swings an ordinary person 10 to 20 years, because people of one age differ by
// about 8 mL/kg/min and the average falls only ~0.5 per year.)
//
//   1. Reference mean VO2max for your age and sex: Loe H, Rognmo O, Saltin B,
//      Wisloff U. PLoS ONE 8(5):e64319 (2013), HUNT 3 Fitness Study, Table 2,
//      mean mL/kg/min by decade (midpoints 24.5 ... 74.5, held flat outside):
//
//        20-29  30-39  40-49  50-59  60-69  70+
//   men   54.4   49.1   47.2   42.6   39.2  35.3
//   women 43.0   40.0   38.4   34.4   31.1  28.3
//
//      The 70+ group is placed at 74.5, an assumption (the paper's group is
//      open-ended). Under 25 the 20-29 mean is used as is.
//   2. Mortality per unit of fitness: Kodama S et al. JAMA 301(19):2024-35
//      (2009), meta-analysis of 33 studies: pooled all-cause mortality RR 0.87
//      (95% CI 0.84-0.90) per 1-MET (3.5 mL/kg/min) higher VO2max.
//   3. Mortality to years: Gompertz slope 0.09165 per year of age, the constant
//      Levine et al. use to turn a mortality score into an age (PhenoAge,
//      Aging 10:573-591 (2018), as corrected in PLoS Med). So one MET is
//      ln(0.87)/0.09165 = -1.52 years, 0.434 years per mL/kg/min.
//
// HONESTY: ESTIMATE tier. The RR comes from lab-measured fitness in healthy
// adults and ours is a wrist-heart-rate estimate (noisier, which can only
// overstate the effect); the cohort is Norwegian; the log-linear step is a
// simplification. The age is floored at 18.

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

/// Mortality risk ratio per 1-MET higher VO2max (Kodama 2009).
const double fitnessRiskRatioPerMet = 0.87;

/// Gompertz slope per year of age (Levine 2018, corrected).
const double fitnessGompertzSlope = 0.09165;

/// mL/kg/min in one MET.
const double _mlPerMet = 3.5;

/// The youngest age reported.
const double fitnessAgeFloor = 18;

class FitnessAge {
  final double ageYears;

  /// True when the floor was applied.
  final bool clamped;
  const FitnessAge({required this.ageYears, required this.clamped});
  Map<String, dynamic> toJson() =>
      {'age_years': round6(ageYears), 'clamped': clamped};
}

double _referenceMean(double age, List<double> norm) {
  if (age <= _normAges.first) return norm.first;
  if (age >= _normAges.last) return norm.last;
  for (var i = 0; i < norm.length - 1; i++) {
    if (age <= _normAges[i + 1]) {
      final t = (age - _normAges[i]) / (_normAges[i + 1] - _normAges[i]);
      return norm[i] + t * (norm[i + 1] - norm[i]);
    }
  }
  return norm.last;
}

/// VO2max-based age from a VO2max (mL/kg/min), the wearer's real [ageYears]
/// and [sex] (`'m'` or `'f'`). [vo2maxConfidence] is the confidence of the
/// VO2max it came from; the result never exceeds it or
/// [vo2maxStandingConfidence].
Metric<FitnessAge> fitnessAge({
  required double vo2max,
  required int? ageYears,
  required String? sex,
  double vo2maxConfidence = vo2maxStandingConfidence,
}) {
  const inputs = ['vo2max_standing', 'age', 'sex'];
  final norm = switch (sex) {
    'm' => _normMen,
    'f' => _normWomen,
    _ => null,
  };
  if (norm == null || ageYears == null || ageYears < 18 || ageYears > 110) {
    return const Metric<FitnessAge>.absent(
      tier: Tier.estimate,
      inputs_used: inputs,
      note: 'needs the age and sex in the profile',
    );
  }
  if (!vo2max.isFinite || vo2max <= 0) {
    return const Metric<FitnessAge>.absent(
      tier: Tier.estimate,
      inputs_used: inputs,
      note: 'no usable VO2max',
    );
  }
  final gap = vo2max - _referenceMean(ageYears.toDouble(), norm);
  final yearsPerMl =
      -math.log(fitnessRiskRatioPerMet) / fitnessGompertzSlope / _mlPerMet;
  final raw = ageYears - gap * yearsPerMl;
  final age = math.max(fitnessAgeFloor, raw);
  return Metric<FitnessAge>(
    value: FitnessAge(ageYears: age, clamped: raw < fitnessAgeFloor),
    confidence: math.min(vo2maxConfidence, vo2maxStandingConfidence),
    tier: Tier.estimate,
    inputs_used: inputs,
    note: 'your age shifted by how far your VO2max sits from the average for '
        'your age and sex, at the all-cause mortality rate per MET '
        '(Kodama 2009, Levine 2018, HUNT 3); fitness only, not biological age',
  );
}
