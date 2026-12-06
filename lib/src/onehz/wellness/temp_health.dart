// WELLNESS — relative skin-temp health signals (illness flag + menstrual).
//
// Both operate on the RAW NIGHTLY-MEAN skin-temp in the device's own unit —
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
//
// 2. Menstrual 3-over-6 / coverline (Shilaih 2018) — classic fertility-awareness
//    rule on nightly temp: a coverline = max of the prior 6 nights; ovulation is
//    CONFIRMED retrospectively when 3 consecutive nights exceed the coverline by
//    a threshold. This is CONFIRMATION ONLY — never forward prediction.

import '../types.dart';
import '../util.dart';
import '../foundations/baseline.dart';
import 'cycle_lengths.dart' show cycleLengthImplausibleGapDays;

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

// ---------------------------------------------------------------------------
// 2. Menstrual 3-over-6 / coverline
// ---------------------------------------------------------------------------

class OvulationEvent {
  final int index; // index of the 3rd confirming night (confirmation day)
  final String date;
  final double coverline; // the coverline that was crossed
  final int estimatedOvulationIndex; // ~the night BEFORE the shift (retro)
  const OvulationEvent(
      this.index, this.date, this.coverline, this.estimatedOvulationIndex);
  Map<String, dynamic> toJson() => {
        'confirmation_index': index,
        'date': date,
        'coverline': round6(coverline),
        'estimated_ovulation_index': estimatedOvulationIndex,
      };
}

/// Retrospective ovulation CONFIRMATION via the 3-over-6 coverline rule on
/// nightly-mean relative temp.
///
/// For each candidate night i: the coverline = max of the prior [lookback]
/// nights; if night i and the next ([confirm]-1) nights all exceed
/// (coverline + [threshold]), ovulation is confirmed, estimated at the night
/// just before the rise (i-1).
///
/// UNITS: [threshold] is in WHATEVER UNIT [nightlyTemp] carries — this function
/// is unit-agnostic and cannot check, so there is NO default: it used to be 1.0
/// (documented as ADC counts) while the caller passed z-scores, which silently
/// turned the classic ~0.2 °F rule into "one whole SD above the prior 6 nights"
/// and confirmed ovulation essentially never. Pass the threshold in the unit of
/// the series you hand in, and set [inputLabel] so the envelope names it.
///
/// HONESTY: confirmation ONLY — this NEVER predicts a future ovulation. Returns
/// all detected events over the series. `relative` tier — never an absolute
/// temperature.
///
/// UNCALLED TODAY, AND THE CONDITION FOR CALLING IT IS A THRESHOLD. edge
/// unwired it after passing z-scores against a 1.0 default (see the note at the
/// old call site in local_repository_impl.dart). restoring it needs a threshold
/// defensible IN THE UNIT PASSED, ON THIS SENSOR, with a stated basis — not a
/// number chosen because it makes events appear. nobody has one yet.
///
/// AN EMPTY EVENT LIST IS NOT AN ANSWER ABOUT HER BODY. the temperature channel
/// is populated at ~1.5% of a sleep window on real data, so a null coverline
/// result is dominated by measurement failure, not physiology. the app may make
/// a statement about its own detector and never about her ovulation. the word
/// "anovulatory", and every paraphrase of it, stays out of this codebase and
/// out of the copy. whatever renders this either says nothing in the no-event
/// state or states the coverage it had IN THE SAME SENTENCE, with no
/// cycle-level interpretation — not in a footnote, not on a second screen.
Metric<List<OvulationEvent>> menstrualCoverline(
  List<String> dates,
  List<double?> nightlyTemp, {
  required double threshold,
  int lookback = 6,
  int confirm = 3,
  String inputLabel = 'nightly_skin_temp',
}) {
  final inputs = [inputLabel];
  final n = nightlyTemp.length;
  if (n < lookback + confirm) {
    return Metric<List<OvulationEvent>>.absent(
      tier: Tier.relative,
      inputs_used: inputs,
      note: 'too few nights for a 3-over-6 coverline confirmation',
    );
  }
  final events = <OvulationEvent>[];
  var i = lookback;
  while (i <= n - confirm) {
    // Coverline = max of prior `lookback` VALID nights.
    final prior = <double>[];
    for (var j = i - lookback; j < i; j++) {
      final v = nightlyTemp[j];
      if (v != null) prior.add(v);
    }
    if (prior.length < lookback) {
      i++;
      continue;
    }
    final coverline = prior.reduce((a, b) => a > b ? a : b);
    // Need `confirm` consecutive valid nights all above coverline + threshold.
    var ok = true;
    for (var k = 0; k < confirm; k++) {
      final v = nightlyTemp[i + k];
      if (v == null || v < coverline + threshold) {
        ok = false;
        break;
      }
    }
    if (ok) {
      final confIdx = i + confirm - 1;
      events.add(OvulationEvent(confIdx, dates[confIdx], coverline, i - 1));
      // Jump past this luteal rise to avoid re-detecting the plateau.
      i += confirm;
    } else {
      i++;
    }
  }
  return Metric<List<OvulationEvent>>(
    value: events,
    confidence: events.isEmpty ? 0.4 : 0.6,
    tier: Tier.relative,
    inputs_used: inputs,
    note: 'Retrospective ovulation CONFIRMATION only (3-over-6 coverline on '
        'RELATIVE temp ADC). NEVER a forward fertility prediction.',
  );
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
    if (len > cycleLengthImplausibleGapDays) continue;
    if (elapsed > 1.5 * len) continue; // stale log, not a long luteal phase
    if (elapsed >= len / 2) out[i] = true;
  }
  return out;
}
