// WELLNESS: first-night illness watch.
//
// [illnessCusum] and [multivariateAnomaly] both wait for a second night. This
// one answers on the first: is tonight's skin temperature raised, with resting
// heart rate or breathing rate, against this person's own last 28 days?
//
// All three rise with infection (Smarr et al., Sci Rep 2020;10:21640; Mishra
// et al., Nat Biomed Eng 2020;4:1208-1220; Miller et al., PLoS ONE
// 2020;15:e0243693). Temperature counts most, but a warm bedroom raises it too,
// so it can never flag alone: heart rate or breathing has to be raised as well.
// HRV is left out, since alcohol and hard training move it just as much.
//
// ESTIMATE: the weights and the limit are this package's own, not published.
// It reports a state, never a diagnosis.

import '../foundations/baseline.dart' show dispersionBelowQuantum;
import '../types.dart';
import '../util.dart';
import 'anomaly.dart' show AnomalyFeatures;

/// Nights a signal needs in its own 28 days before it is used.
const int illnessWatchMinBaseline = 10;

const double _heart = 0.5, _temp = 1.6, _breath = 0.4;
const double _limit = 4.3;

/// How far temperature, and heart rate or breathing, must be raised, in the
/// person's own spread.
const double _raised = 1.5;

/// One wild reading can't count for more than this.
const double _cap = 8;

class IllnessWatchDay {
  final String date;

  /// 1.0 is the limit. Null when temperature, or both of the other two, could
  /// not be judged tonight.
  final double? score;
  final bool flagged;

  /// Each judged signal's rise, biggest first.
  final List<Driver> drivers;
  const IllnessWatchDay(this.date, this.score, this.flagged, this.drivers);

  Map<String, dynamic> toJson() => {
        'date': date,
        if (score != null) 'score': round6(score!),
        'flagged': flagged,
        'drivers': drivers.map((d) => d.toJson()).toList(),
      };
}

/// Judges every night in [feats] against the nights before it.
///
/// [dates] are day labels, oldest first. [luteal] marks nights where a raised
/// temperature is expected from the cycle; temperature is not read on those,
/// so they are not judged and are no part of what is usual.
///
/// Temperature is compared as given, so every night in [feats] must come from
/// one device family.
List<IllnessWatchDay> illnessWatch(
  List<String> dates,
  List<AnomalyFeatures> feats, {
  List<bool>? luteal,
  int baselineDays = 28,
}) {
  if (feats.length != dates.length ||
      (luteal != null && luteal.length != dates.length)) {
    throw ArgumentError('dates, feats and luteal must have the same length');
  }
  final day = calendarDays(dates);
  double? temp(int i) => luteal != null && luteal[i] ? null : feats[i].temp;

  // Null when tonight or the history can't support an answer.
  double? rise(
      int i, double? Function(int) read, double floor, double quantum) {
    final now = read(i);
    if (now == null || !now.isFinite) return null;
    final past = <double>[];
    var counted = day[i];
    for (var j = i - 1; j >= 0 && day[i] - day[j] <= baselineDays; j--) {
      final v = read(j);
      if (day[j] == counted || v == null || !v.isFinite) continue;
      counted = day[j];
      past.add(v);
    }
    if (past.length < illnessWatchMinBaseline) return null;
    if (past.every((v) => v == past.first)) return null;
    if (dispersionBelowQuantum(past, quantum)) return null;
    final m = mad(past)!;
    final spread = m > floor ? m : floor;
    if (spread <= 0) return null;
    return ((now - median(past)!) / spread).clamp(-_cap, _cap);
  }

  return [
    for (var i = 0; i < dates.length; i++)
      _judge(
        dates[i],
        heart: rise(i, (j) => feats[j].rhr, 1, 1),
        breath: rise(i, (j) => feats[j].resp, 0.25, 0),
        temp: rise(i, temp, 0, 1),
      ),
  ];
}

IllnessWatchDay _judge(String date,
    {double? heart, double? breath, double? temp}) {
  final drivers = [
    if (temp != null) Driver('temp', roundTo(temp, 6)),
    if (heart != null) Driver('RHR', roundTo(heart, 6)),
    if (breath != null) Driver('resp', roundTo(breath, 6)),
  ]..sort((a, b) => b.contribution.compareTo(a.contribution));
  if (temp == null || (heart == null && breath == null)) {
    return IllnessWatchDay(date, null, false, drivers);
  }
  double up(double? v) => v == null || v < 0 ? 0 : v;
  final score =
      (_temp * up(temp) + _heart * up(heart) + _breath * up(breath)) / _limit;
  final bodyRaised = up(heart) >= _raised || up(breath) >= _raised;
  return IllnessWatchDay(
      date, score, score >= 1 && temp >= _raised && bodyRaised, drivers);
}
