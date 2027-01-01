// WELLNESS — relative skin-temp illness flag, and the luteal days it needs.
//
// It operates on the RAW NIGHTLY-MEAN skin-temp in the device's own unit —
// NOT a z-score. Each standardises once, internally, against its own window;
// handing them an already-standardised series standardises it twice and the
// thresholds below stop meaning what they say. `nightlySkinTemp` (temp_circadian
// .dart) is the canonical producer and also gates out nights the strap spent
// warming up. NEVER absolute °C / fever.
//
// 1. Skin-temp z-score illness flag (Smarr 2020) — nightly relative-temp z vs a
//    trailing personal baseline; flags a sustained elevation. MUST be
//    cycle-aware: the luteal phase raises distal temp ~0.3 °C ≈ a fever-sized
//    deviation, so when the night is luteal we DOWN-CONFIDENCE and tag the
//    confound instead of crying "illness".

import '../types.dart';
import '../util.dart';
import '../foundations/baseline.dart';

/// Above this, an interval between logged starts is more likely a missed log
/// than a cycle.
const int _implausibleGapDays = 60;

// ---------------------------------------------------------------------------
// 1. Skin-temp z-score illness flag (cycle-aware)
// ---------------------------------------------------------------------------

enum TempFlag { normal, elevated, lutealConfound }

/// Required minimum valid baseline nights before a skin-temp deviation z is
/// computed.
const int tempIllnessMinBaseline = 7;

class TempIllnessDay {
  final String date;
  final TempFlag flag;
  final double? z; // robust z of tonight's temp vs trailing baseline
  final bool luteal;
  final double confidence; // down-weighted in luteal phase

  /// Machine-readable "need_baseline:have=H,need=N" note set on nights that
  /// could not be evaluated for lack of baseline. Null when evaluated.
  final String? need;
  const TempIllnessDay(this.date, this.flag, this.z, this.luteal,
      this.confidence, {this.need});
  Map<String, dynamic> toJson() => {
        'date': date,
        'flag': flag.name,
        if (z != null) 'z': round6(z!),
        'luteal': luteal,
        'confidence': round6(confidence),
        if (need != null) 'note': need,
      };
}

/// Nightly relative skin-temp z-score illness flag, cycle-aware.
///
/// [dates] labels; [nightlyTemp] the RAW nightly-mean skin-temp in the device's
/// own unit (gen4 ADC counts, gen5 centi-°C) — `nightlySkinTemp(...).value.mean`
/// is the canonical producer. Null = missing night. [luteal] OPTIONAL per-night
/// luteal-phase flag (true => suppress). [baselineDays] trailing robust-baseline
/// window; [zThresh] flag elevation above this robust z; [persistDays]
/// consecutive elevated nights required. [maxGapNights] unscored nights in a
/// row that carry the run instead of breaking it (as in `illnessCusum`).
///
/// DO NOT PASS A Z-SCORE. This function standardises internally against its own
/// trailing window (`robustBaseline(...).modZ`), so a pre-standardised series
/// gets standardised twice and `zThresh = 2.0` stops meaning anything: an
/// already-z-scored value whose own denominator came from as few as 3 nights
/// carries ~50 % relative error before this ever sees it. The function cannot
/// detect the unit — the contract is the only guard there is, which is why it
/// is written here in capitals rather than left in a header line. (Smarr et al.,
/// Sci Rep 2020;10:21640 reports +0.63 °C against a per-subject baseline and
/// supplies NO z threshold; 2.0 is ours, on an uncalibrated relative channel.)
///
/// HONESTY: when MAD baseline is degenerate (quantized/flat) we report null z
/// and stay `normal` — we never invent a deviation. In luteal nights an
/// elevation is tagged `lutealConfound` (not `elevated`) and confidence is
/// halved, because luteal warming mimics fever on a relative sensor.
List<TempIllnessDay> tempIllnessFlag(
  List<String> dates,
  List<double?> nightlyTemp, {
  List<bool>? luteal,
  int baselineDays = 21,
  double zThresh = 2.0,
  int persistDays = 2,
  int minBaseline = tempIllnessMinBaseline,
  int maxGapNights = 2,
}) {
  final n = nightlyTemp.length;
  final out = <TempIllnessDay>[];
  // CALENDAR days, not rows — see [calendarDays].
  final day = calendarDays(dates);
  var elevatedRun = 0;
  var lastScoredDay = -1 << 20;
  for (var i = 0; i < n; i++) {
    final t = nightlyTemp[i];
    final lut = (luteal != null && i < luteal.length) ? luteal[i] : false;
    final window = <double>[];
    for (var j = i - 1; j >= 0; j--) {
      if (day[i] - day[j] > baselineDays) break;
      final v = nightlyTemp[j];
      if (v != null) window.add(v);
    }
    if (t == null || window.length < minBaseline) {
      // RHR-style need_baseline note when tonight HAS a temp but the baseline
      // is too short (no fabricated deviation).
      final need = t != null
          ? needBaselineNote(have: window.length, need: minBaseline)
          : null;
      out.add(
          TempIllnessDay(dates[i], TempFlag.normal, null, lut, 0.0, need: need));
      // An unscored night carries the run; the gap check below decides when
      // the calendar break is long enough to end it.
      continue;
    }
    final base = robustBaseline(window, minValid: minBaseline);
    final zz = base.modZ(t); // null if MAD degenerate
    if (zz == null) {
      // Can't standardize honestly -> stay normal, confidence 0.
      out.add(TempIllnessDay(dates[i], TempFlag.normal, null, lut, 0.0));
      continue;
    }
    // "N nights running" means CONSECUTIVE NIGHTS, not consecutive rows — but
    // a gap of one or two unscored nights is not a break. Skin temp goes
    // unscored exactly when someone is ill: the strap gets re-seated (the
    // night never settles), sleep goes undetected, or a warm room fails the
    // ambient check. Resetting on every such night meant three fever nights in
    // four, or any alternate-night pattern, could never reach [persistDays].
    // A short gap neither advances nor resets the run; a long one ends it.
    if (day[i] - lastScoredDay > 1 + maxGapNights) elevatedRun = 0;
    lastScoredDay = day[i];
    final elevated = zz >= zThresh;
    if (elevated) {
      elevatedRun++;
    } else {
      elevatedRun = 0;
    }
    TempFlag flag;
    double conf;
    if (!elevated || elevatedRun < persistDays) {
      flag = TempFlag.normal;
      conf = elevated ? 0.3 : 0.6; // single elevated night = low confidence
    } else if (lut) {
      // Sustained elevation but luteal: it is the dominant confound.
      flag = TempFlag.lutealConfound;
      conf = 0.35; // honest: cannot separate luteal warming from illness
    } else {
      flag = TempFlag.elevated;
      conf = 0.7;
    }
    out.add(TempIllnessDay(dates[i], flag, zz, lut, conf));
  }
  return out;
}

/// Per-night "is this date in the SECOND HALF of the cycle it belongs to",
/// parallel to [dates]. All-false when there is nothing to count from.
///
/// Each date walks back to its NEAREST PRECEDING logged start — NOT through
/// `getCycle`, which counts from the LAST start only and therefore produces
/// nonsense for every historical day. The cycle's length is the gap to the NEXT
/// logged start; the still-open cycle uses the median of her own completed
/// gaps (15 to 60 days), and with no completed cycle there is no length to use,
/// so the open cycle contributes nothing rather than a guess. One completed
/// cycle is enough to give the open one a length.
///
/// A closed cycle longer than the 60 day cap is a missed log and counts for
/// nothing.
///
/// A date more than 1.5 cycles past its start is a lapse in logging, not a
/// four-week luteal phase — it stops counting.
List<bool> lutealFlags(List<String> dates, List<String> cycleStartDates) {
  final out = List<bool>.filled(dates.length, false);
  // Labels parsed as UTC midnight, as in [_isNextDay]: at local midnight a
  // span holding the 23 h spring-forward day floors one day short in `inDays`,
  // which shortens that cycle and moves its midpoint night.
  DateTime? day(String s) => DateTime.tryParse('${s}T00:00:00Z');
  final starts = <DateTime>[
    for (final s in cycleStartDates)
      if (day(s) != null) day(s)!,
  ]..sort();
  if (starts.isEmpty) return out;

  final gaps = <double>[
    for (var i = 1; i < starts.length; i++)
      starts[i].difference(starts[i - 1]).inDays.toDouble(),
  ].where((g) => g >= 15 && g <= 60).toList();
  final medianGap = median(gaps);

  for (var i = 0; i < dates.length; i++) {
    final d = day(dates[i]);
    if (d == null) continue;
    // Nearest PRECEDING start (inclusive: the start day is cycle day 1).
    var si = -1;
    for (var k = 0; k < starts.length; k++) {
      if (starts[k].isAfter(d)) break;
      si = k;
    }
    if (si < 0) continue; // before she ever logged — nothing to count from
    final elapsed = d.difference(starts[si]).inDays;
    // Closed cycle → its own measured length. Open cycle → her median, if she
    // has one.
    final len = si + 1 < starts.length
        ? starts[si + 1].difference(starts[si]).inDays.toDouble()
        : medianGap;
    if (len == null || len < 15) continue;
    // a gap past the cycle cap is a missed log, not a cycle
    if (len > _implausibleGapDays) continue;
    if (elapsed > 1.5 * len) continue; // stale log, not a long luteal phase
    if (elapsed >= len / 2) out[i] = true;
  }
  return out;
}
