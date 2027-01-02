// CLINICAL: resilience. How well the nights of the last two weeks made up for
// what the days asked. Five levels and a 0-100 score, plus every part of it.
//
// The idea is allostatic load (McEwen 1998, N Engl J Med 338:171-179): stress is
// not the problem, stress without recovery is. Overnight HRV, resting heart rate
// and sleep stand for recovery (Thayer et al. 2012, Neurosci Biobehav Rev
// 36:747-756; Germain & Dretsch 2016, Sleep 39:963-965), daytime HRV against the
// person's own normal for how much stress and calm the day held.
//
// At equal nights MORE stress scores HIGHER: more was carried for the same
// recovery. Stress costs resilience only through worse nights, so a caller must
// not word it as the thing pulling the score down.
//
// ESTIMATE. The weights and limits are tuned constants, not clinical cuts, and
// have not been checked against a health outcome. Deep and REM come from the
// stager and carry its error.

import 'dart:math' as math;

import '../types.dart';
import '../util.dart';

/// Days looked back on. The newest counts double the oldest.
const int resilienceDays = 14;

/// Complete days needed inside those before anything is reported.
const int resilienceMinDays = 7;

const int _minReadings = 12; // still, awake 5-min readings a day needs (1 h)
const int _normalDays = 14; // earlier days the daytime normal comes from
const int _normalReach = 30; // and how old they may be
const int _minNormalDays = 3;
const int _ownNights = 60; // nights the own average of HRV and RHR spans

// A reading is stressed or calm past this distance from the own normal, in ms
// over night HRV^0.3: people with a high HRV also swing by more ms.
const double _steady = 0.5;
const double _swing = 0.3;

const double _base = 18.5;
const double _perStressed = 40; // points for a whole day of it
const double _perCalm = 20;
const double _bend = 0.0045; // a very good night counts for more than its sum
const double _worstNight = -60; // below this the bend would turn back up
const List<double> _limits = [30, 43.5, 56.5, 70];

enum ResilienceLevel { low, fair, good, high, veryHigh }

/// One calendar day and the night that ended that morning.
class ResilienceDay {
  /// Calendar day number, any epoch. Only the distance between days counts.
  final int day;

  /// RMSSD (ms) of each still, awake 5 minutes, timing error taken out. Empty
  /// when the day could not be read.
  final List<double> daytimeRmssdMs;

  final double? asleepHours;

  /// Share of the time in bed asleep, 0..1.
  final double? efficiency;
  final double? deepHours;
  final double? remHours;
  final double? nightRmssdMs;
  final double? restingHr;

  /// Hours from the night's lowest heart rate to waking, see [settledHours].
  final double? settledHrHours;

  const ResilienceDay({
    required this.day,
    this.daytimeRmssdMs = const [],
    this.asleepHours,
    this.efficiency,
    this.deepHours,
    this.remHours,
    this.nightRmssdMs,
    this.restingHr,
    this.settledHrHours,
  });
}

/// What one day held. Each night part is in points against an ordinary night,
/// so above 0 helped and below 0 cost.
class ResilienceDayParts {
  final int day;

  /// Share of the readable awake time, 0..1.
  final double stressed;
  final double calm;

  final double sleepLength;
  final double sleepEfficiency;
  final double deepAndRem;
  final double hrvTrend;
  final double restingHr;
  final double settling;

  const ResilienceDayParts({
    required this.day,
    required this.stressed,
    required this.calm,
    required this.sleepLength,
    required this.sleepEfficiency,
    required this.deepAndRem,
    required this.hrvTrend,
    required this.restingHr,
    required this.settling,
  });

  /// The night as a whole, 0 = ordinary.
  double get recovery {
    final sum = math.max(
        sleepLength +
            sleepEfficiency +
            deepAndRem +
            hrvTrend +
            restingHr +
            settling,
        _worstNight);
    return sum + _bend * sum * sum;
  }

  Map<String, dynamic> toJson() => {
        'day': day,
        'stressed': round6(stressed),
        'calm': round6(calm),
        'recovery': round6(recovery),
        'sleep_length': round6(sleepLength),
        'sleep_efficiency': round6(sleepEfficiency),
        'deep_and_rem': round6(deepAndRem),
        'hrv_trend': round6(hrvTrend),
        'resting_hr': round6(restingHr),
        'settling': round6(settling),
      };
}

class Resilience {
  final ResilienceLevel level;

  /// 0..100.
  final double score;

  /// How far into [level] the score is, 0..1.
  final double withinLevel;

  /// Weighted over the days used.
  final double stressed;
  final double calm;
  final double recovery;

  /// The complete days behind it, oldest first.
  final List<ResilienceDayParts> days;

  const Resilience({
    required this.level,
    required this.score,
    required this.withinLevel,
    required this.stressed,
    required this.calm,
    required this.recovery,
    required this.days,
  });

  Map<String, dynamic> toJson() => {
        'level': level.name,
        'score': round6(score),
        'within_level': round6(withinLevel),
        'stressed': round6(stressed),
        'calm': round6(calm),
        'recovery': round6(recovery),
        'days': [for (final d in days) d.toJson()],
      };
}

/// Resilience as of the last of [days], which must be ascending. Pass about 75
/// days: 14 to score and the 60 nights their own averages reach back to. Fewer
/// works, the averages are then over what there is.
///
/// All days must come from the SAME device family: two bands read different HRV
/// on one wrist, and that offset would show up as a trend. A day missing any
/// part is left out, never filled in. Absent with `need_baseline` below
/// [resilienceMinDays] complete days.
Metric<Resilience> resilience(List<ResilienceDay> days) {
  const inputs = ['rr', 'hr', 'sleep'];
  if (!isStrictlyAscending(days.length, (i) => days[i].day)) {
    throw ArgumentError('days must be ascending');
  }
  final parts = [
    for (var i = 0; i < days.length; i++)
      if (days.last.day - days[i].day < resilienceDays)
        if (_dayParts(days, i) case final p?) p
  ];
  if (parts.length < resilienceMinDays) {
    return Metric.absent(
      tier: Tier.estimate,
      inputs_used: inputs,
      note: needBaselineNote(have: parts.length, need: resilienceMinDays),
    );
  }

  final w = [for (final p in parts) _recency(days.last.day - p.day)];
  double over(double Function(ResilienceDayParts) f) =>
      _weighted([for (final p in parts) f(p)], w);
  final stressed = over((p) => p.stressed);
  final calm = over((p) => p.calm);
  final recovery = over((p) => p.recovery);
  final score = (_base + _perStressed * stressed + _perCalm * calm + recovery)
      .clamp(0.0, 100.0)
      .toDouble();
  final level = _limits.where((l) => score >= l).length;
  final from = level == 0 ? 0.0 : _limits[level - 1];
  final to = level == _limits.length ? 100.0 : _limits[level];
  return Metric(
    value: Resilience(
      level: ResilienceLevel.values[level],
      score: score,
      withinLevel: (score - from) / (to - from),
      stressed: stressed,
      calm: calm,
      recovery: recovery,
      days: parts,
    ),
    confidence: 0.6 * parts.length / resilienceDays,
    tier: Tier.estimate,
    inputs_used: inputs,
    note: '${parts.length} of the last $resilienceDays days',
  );
}

/// 2 for today down to 1 for the oldest day looked at.
double _recency(int age) => 2 - age / (resilienceDays - 1);

double _weighted(List<double> v, List<double> w) {
  var s = 0.0, t = 0.0;
  for (var i = 0; i < v.length; i++) {
    s += v[i] * w[i];
    t += w[i];
  }
  return s / t;
}

bool _ok(double? v) => v != null && v.isFinite && v > 0;

ResilienceDayParts? _dayParts(List<ResilienceDay> days, int at) {
  final d = days[at];
  final asleep = d.asleepHours, eff = d.efficiency;
  final deep = d.deepHours, rem = d.remHours, settled = d.settledHrHours;
  if (!_ok(asleep) || !_ok(eff) || eff! > 1) return null;
  if (!_ok(d.nightRmssdMs) || !_ok(d.restingHr)) return null;
  // No deep, no REM or a low right at waking are real answers, not gaps.
  for (final v in [deep, rem, settled]) {
    if (v == null || !v.isFinite || v < 0) return null;
  }
  final readings = d.daytimeRmssdMs.where(_ok).toList();
  if (readings.length < _minReadings) return null;

  final usual = <double>[]; // earlier days' middle, newest first
  final lnHrv = <double>[], rhr = <double>[]; // own nights, this one included
  final recentLn = <double>[], recentW = <double>[], nearHrv = <double>[];
  for (var i = at; i >= 0; i--) {
    final o = days[i], age = d.day - o.day;
    if (age >= _ownNights) break;
    if (age > 0 && age <= _normalReach && usual.length < _normalDays) {
      final v = o.daytimeRmssdMs.where(_ok).toList();
      if (v.length >= _minReadings) usual.add(median(v)!);
    }
    if (_ok(o.restingHr)) rhr.add(o.restingHr!);
    if (_ok(o.nightRmssdMs)) {
      final ln = math.log(o.nightRmssdMs!);
      lnHrv.add(ln);
      if (age <= resilienceDays) nearHrv.add(o.nightRmssdMs!);
      if (age < resilienceDays) {
        recentLn.add(ln);
        recentW.add(_recency(age));
      }
    }
  }
  if (usual.length < _minNormalDays) return null;

  final normal = median(usual)!;
  final edge = _steady * math.pow(median(nearHrv)!, _swing);
  double share(bool Function(double gap) f) =>
      readings.where((v) => f(v - normal)).length / readings.length;

  final trend = (_weighted(recentLn, recentW) - mean(lnHrv)!).clamp(-0.3, 0.1);
  final rhrUp = (d.restingHr! - mean(rhr)!).clamp(-2.7, 8.0);
  return ResilienceDayParts(
    day: d.day,
    stressed: share((g) => g < -edge),
    calm: share((g) => g > edge),
    sleepLength: 4.5 * (math.min(asleep!, 9.0) - 7),
    sleepEfficiency: 32 * (eff - 0.87),
    deepAndRem: 3 * (deep! + math.min(rem!, 1.3) - 3.1),
    hrvTrend: 75.0 * trend,
    restingHr: -2.2 * rhrUp,
    settling: 6.5 * (math.min(settled!, 6.0) - 2.7),
  );
}

/// Hours from the lowest heart rate of a night to waking: the later it bottoms
/// out, the longer the body was still working. Smoothed over 35 minutes so one
/// low stretch does not decide it. [hr] per second, 0 where there was none, at
/// ascending [tsSec]. Null when under 60% of the night has a heart rate.
double? settledHours({
  required List<double> hr,
  required List<int> tsSec,
  required int onsetSec,
  required int wakeSec,
}) {
  if (hr.length != tsSec.length) {
    throw ArgumentError('hr and tsSec differ in length');
  }
  const binSec = 300;
  final bins = <int, List<double>>{};
  final seen = <int>{};
  for (var i = 0; i < hr.length; i++) {
    final t = tsSec[i];
    if (t < onsetSec || t >= wakeSec) continue;
    if (!(hr[i] >= 30 && hr[i] <= 140)) continue;
    (bins[(t - onsetSec) ~/ binSec] ??= []).add(hr[i]);
    seen.add(t);
  }
  if (seen.isEmpty || seen.length < 0.6 * (wakeSec - onsetSec)) return null;
  // A block needs a minute of readings: a few stray seconds are not a low.
  final mid = {
    for (final e in bins.entries)
      if (e.value.length >= 60) e.key: median(e.value)!,
  };
  int? low;
  var lowest = double.infinity;
  for (final k in mid.keys.toList()..sort()) {
    final near = [for (var j = k - 3; j <= k + 3; j++) mid[j]].nonNulls.toList();
    if (near.length < 4) continue; // too little round it to trust a low
    final v = mean(near)!;
    if (v < lowest) {
      lowest = v;
      low = k;
    }
  }
  return low == null ? null : (wakeSec - onsetSec - low * binSec) / 3600;
}
