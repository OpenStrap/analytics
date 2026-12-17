// WELLNESS — relative skin-temp circadian analysis.
//
// Catalog: "Wrist circadian-temp: cosinor + IS/IV/RA/L5/M10 (Sarabia/Madrid
// 2008). Best-matched to our relative single-site sensor; no calibration.
// ANTIPHASE to core — de-mask with activity/ambient." `24/7 · MED-HIGH (phase
// only)`.
//
// Two complementary descriptions of the daily rhythm on the RELATIVE skin-temp
// ADC (raw counts, NEVER °C):
//   1. Parametric cosinor (reuse clinical/cosinor.dart) -> acrophase/amplitude.
//   2. Nonparametric circadian statistics (Witting/van Someren):
//      IS  interdaily stability       (rhythm strength vs population of days)
//      IV  intradaily variability      (fragmentation)
//
// M10, L5 AND RA ARE WITHHELD — not null-when-unobserved, absent from the type.
// The series this runs on is median-centred, so it is SIGNED, and
// RA = (M10−L5)/(M10+L5) has a denominator that crosses zero: the "relative
// amplitude" flips sign and blows up on a series whose warm and cool windows
// straddle the centre. M10/L5 go with it because their only published use is
// RA and because a "warmest 10 h" of a centred series is not a level. IS/IV
// need no such level and stay.
//
// PER-DEVICE (device.dart contract). gen4 reports skin temperature as a raw
// ADC count and gen5 as centi-°C; they arrive in ONE array with no unit. A
// cosinor amplitude is unit-bearing, so an amplitude computed here is only
// comparable to another of the SAME family — hence [TempCircadian.unit], which
// exists so that no screen and no aggregate ever puts the two side by side.
// The de-mask motion gate is also per-family: on our own captures the resting
// accel noise floor differs ~4x between the families (gen4 |‖a‖−1| median
// 0.034 g / p90 0.058 g; gen5+MG median 0.007–0.012 g / p90 0.018–0.024 g), so
// one shared gate either de-masks half a gen4 night or nothing on a gen5 one.
// Unknown family REFUSES.
//
// HONESTY: phase only. No absolute °C, no fever, no core temperature, and the
// antiphase relationship to core is not to be quietly inverted for a nicer
// chart. Charging happens at a consistent time for most people, so the off-wrist
// gap is PHASE-LOCKED and biases the rhythm — the de-masking exists for that.

import 'dart:math' as math;
import '../device.dart';
import '../types.dart';
import '../util.dart';
import '../clinical/cosinor.dart';

class CircadianNonparam {
  final double interdailyStability; // IS, 0..1 (higher = more stable)
  final double intradailyVariability; // IV, ~0..2 (higher = more fragmented)
  final int epochsPerDay;
  final int nDays;
  const CircadianNonparam({
    required this.interdailyStability,
    required this.intradailyVariability,
    required this.epochsPerDay,
    required this.nDays,
  });
  Map<String, dynamic> toJson() => {
        'interdaily_stability': round6(interdailyStability),
        'intradaily_variability': round6(intradailyVariability),
        'epochs_per_day': epochsPerDay,
        'n_days': nDays,
      };
}

class TempCircadian {
  final CosinorFit? cosinorFit;
  final CircadianNonparam? nonparam;

  /// The unit the input series was in — `adc_counts` (gen4) or `centi_c`
  /// (gen5). The cosinor AMPLITUDE is in this unit. Two families' amplitudes
  /// are not comparable and must never be pooled, plotted together or
  /// converted; nothing here is °C on screen.
  final String unit;
  const TempCircadian(this.cosinorFit, this.nonparam, this.unit);
  Map<String, dynamic> toJson() => {
        if (cosinorFit != null) 'cosinor': cosinorFit!.toJson(),
        if (nonparam != null) 'nonparam': nonparam!.toJson(),
        'unit': unit,
      };
}

/// What each family's skin-temp column actually holds, how still "still" is on
/// its accelerometer, and how far BELOW a night's own level a reading can fall
/// and still be skin. All three are sensor properties, not physiology.
class _TempCal {
  final String unit;

  /// g of |‖a‖ − 1| above which an epoch is masked. Null = the family sends
  /// no accelerometer with its temperature (a ring), so nothing is masked.
  final double? motionGate;

  /// One-sided settle band, in [unit]: a sample more than this far BELOW the
  /// night's median is not settled skin (see [nightlySkinTemp]). Null = this
  /// family has no measured band, so the settled mean REFUSES for it rather
  /// than borrow gen4's counts.
  final double? settleBandLow;

  /// True when [settleBandLow] was set on synthetic nights, not real ones:
  /// the settled mean is then served at half confidence and says so.
  final bool provisional;
  const _TempCal(this.unit, this.motionGate, this.settleBandLow,
      {this.provisional = false});
}

const Map<String, _TempCal> _tempCal = {
  // gen4's 40 counts: on the 8 real gen4 nights in whoop-4.db the seven clean
  // nights keep 94.4–100.0 % of their sleep-window samples above
  // (night median − 40), while the one night carrying a two-hour cold segment
  // keeps 78.7 %. The band is ~6× the 6.47-count between-night SD and ~1.4× the
  // 29.3-count corpus-wide circadian range, so ordinary rhythm survives it.
  'gen4': _TempCal('adc_counts', 0.10, 40.0),
  // gen4 since edge algo 146 (OpenStrap/edge#1057): skin temperature is the
  // v24 u16@72 candidate (protocol parseV24Status), a different channel from
  // the u16@68 the 40 counts above were measured on, so it gets its own band.
  // 20 counts, measured on 5 real WHOOP 4.0 nights (one strap, one wearer,
  // fw 41.17.6.0): the four clean nights keep 100.0 % of their sleep-window
  // samples above (night median - 20); their lowest 1 % sits 11-17 counts
  // below the median. The night with a 115-minute off-body segment (~58 counts
  // below) keeps 67.9 %, so it refuses under the 0.80 floor. 15 counts would
  // keep 99.9-100.0 %; 60 would let that segment through as skin. After a
  // don the strap starts 264-313 and stays within 20 counts of its 2-3 h
  // plateau after at most 6.5 minutes (10 counts: 18 min; 3 counts: 30 min).
  // RELATIVE: no thermometer check yet, the 0.1 degC scale is not claimed.
  'gen4_u16_72': _TempCal('adc_counts', 0.10, 20.0),
  // gen5 has NO measured band. The exports carry 106 (W5) and 933 (MG) non-zero
  // skin-temp rows in total — not one night clears the 60-sample floor — so
  // there is nothing to calibrate against. Scaling gen4's 40 counts by a
  // counts-per-°C guess would be gen4's number wearing a gen5 badge, which is
  // exactly what device.dart's contract forbids. Fill this in from gen5 nights,
  // not from arithmetic.
  'gen5': _TempCal('centi_c', 0.04, null),
  // The rings (Ultrahuman, Colmi, Oura): finger skin temperature in centi-°C,
  // one reading per 5-minute record (Colmi: per 30-minute slot; Oura: per
  // temperature event), no accelerometer beside it. PROVISIONAL, set on synthetic nights because no real ring
  // night exists yet (test/onehz/wellness_test.dart, "ring settle band"):
  // a settled finger night sits within ~0.3 °C of its own median with a
  // ~1.5 °C rise over the first half hour after onset, while a ring that is
  // loose or just put on reads 2-5 °C low. 150 centi-°C keeps every clean
  // synthetic night whole and trims every cold segment. Replace from real
  // ring nights, the way gen4's 40 counts were measured.
  'ultrahuman': _TempCal('centi_c', null, 150.0, provisional: true),
  'colmi': _TempCal('centi_c', null, 150.0, provisional: true),
  'oura': _TempCal('centi_c', null, 150.0, provisional: true),
};

/// A nightly skin-temp mean that knows how much of the night it is made of.
class SettledSkinTemp {
  /// Mean of the SETTLED samples only (see [nightlySkinTemp]), in [unit].
  final double mean;

  /// Fraction of the night's valid samples that were settled, 0..1. This is the
  /// scalar RD-15 asks for (`skin_temp_settled_fraction`) — persist it.
  final double settledFraction;

  /// `adc_counts` (gen4) or `centi_c` (gen5). Never °C on screen.
  final String unit;

  /// The family's settle band was set on synthetic nights ([_TempCal]).
  final bool provisional;
  const SettledSkinTemp(this.mean, this.settledFraction, this.unit,
      {this.provisional = false});
  Map<String, dynamic> toJson() => {
        'mean': round6(mean),
        'settled_fraction': round6(settledFraction),
        'unit': unit,
        if (provisional) 'provisional': true,
      };
}

/// Minimum settled fraction a night must reach before its skin-temp mean may be
/// USED as a measurement. 0.80 is the audit's floor and costs one night in
/// eight on the real gen4 corpus.
const double kMinSettledFraction = 0.80;

/// Nightly skin-temp mean over the SETTLED portion of a sleep window.
///
/// THE PROBLEM THIS EXISTS FOR. The plain mean of a sleep window's skin-temp
/// samples cannot tell a fever from a strap that was just put on. On the real
/// gen4 corpus one night carries a two-hour segment ~100 counts below the rest
/// of that same night — a cold strap, HR present throughout, so not off-wrist,
/// just not yet at skin temperature — and it displaces that night's mean by
/// more than the entire 29.3-count daily rhythm. Every consumer of the nightly
/// mean (readiness's temp driver, `tempIllnessFlag`, `multivariateAnomaly`'s
/// temp column, `tempCircadian`) inherits that displacement.
///
/// THE RULE. A sample is SETTLED when it sits no more than the family's
/// [_TempCal.settleBandLow] BELOW the night's own median. One-sided on purpose:
/// warm-up and off-wrist both read LOW, while a fever reads HIGH and must pass
/// through untouched — a symmetric band would delete the signal the channel
/// exists for.
///
/// Returns the settled mean plus the settled fraction. ABSENT when the family
/// has no measured band, when there are fewer than [minSamples] valid samples,
/// or when the settled fraction is below [minSettledFraction] — in that last
/// case the night has no usable temperature and the consumer must drop the
/// input, not substitute one.
///
/// The channel itself is NEVER removed or nulled by this: it gates USE.
Metric<SettledSkinTemp> nightlySkinTemp(
  List<AdcSample> samples, {
  required String? deviceFamily,
  double minSettledFraction = kMinSettledFraction,
  int minSamples = 60,
}) {
  const inputs = ['skin_temp_adc', 'device_family'];
  final cal = calibrationFor(_tempCal, deviceFamily);
  if (cal == null || cal.settleBandLow == null) {
    return Metric<SettledSkinTemp>.absent(
      tier: Tier.relative,
      inputs_used: inputs,
      note: unknownFamilyNote(deviceFamily),
    );
  }
  final v = [
    for (final s in samples)
      if (s.valid && s.adc > 0) s.adc
  ];
  if (v.length < minSamples) {
    return Metric<SettledSkinTemp>.absent(
      tier: Tier.relative,
      inputs_used: inputs,
      note: needBaselineNote(have: v.length, need: minSamples),
    );
  }
  final floor = median(v)! - cal.settleBandLow!;
  final kept = [
    for (final x in v)
      if (x >= floor) x
  ];
  final frac = kept.length / v.length;
  if (frac < minSettledFraction) {
    return Metric<SettledSkinTemp>.absent(
      tier: Tier.relative,
      inputs_used: inputs,
      note: 'unsettled_skin_temp:settled=${round6(frac)},'
          'need=${round6(minSettledFraction)} — the strap spent part of this '
          'night below skin temperature (warm-up or off-body), so the nightly '
          'mean is not a measurement of this person',
    );
  }
  return Metric<SettledSkinTemp>(
    value: SettledSkinTemp(mean(kept)!, frac, cal.unit,
        provisional: cal.provisional),
    confidence: frac.clamp(0.0, 1.0) * (cal.provisional ? 0.5 : 1.0),
    tier: Tier.relative,
    inputs_used: inputs,
    note: 'RELATIVE nightly skin-temp mean over the SETTLED portion only '
        '(${round6(frac)} of valid samples, band ${cal.settleBandLow} '
        '${cal.unit} below the night median; one-sided so a fever passes). '
        'Unit is ${cal.unit} — never °C, never compared across families.'
        '${cal.provisional ? ' PROVISIONAL band (synthetic nights, no real '
            'night of this family yet): half confidence.' : ''}',
  );
}

/// Relative skin-temp circadian analysis on a (de-masked) time-series of the
/// relative temp ADC.
///
/// [samples] consecutive AdcSamples of the relative skin-temp channel, in
/// whatever unit [deviceFamily] reports it in. [accel] OPTIONAL co-sampled
/// accel for activity de-masking; when supplied, epochs whose accel motion
/// exceeds the family's gate (in g of deviation from 1 g rest) are dropped
/// before fitting (vasomotor confound). [motionGate] overrides that gate for
/// tests and tuning only — production passes the family and nothing else.
/// [epochMin] the binning interval in minutes for the nonparametric statistics
/// (van Someren standard is hourly; we allow finer).
///
/// [deviceFamily] is the ingest-stamped id. NULL — every pre-schema-41 row,
/// every import, every raw replay — REFUSES, because a gen4 ADC count and a
/// gen5 centi-°C in the same array cannot be told apart afterwards.
///
/// [tzOffsetResolver] maps a unix-second timestamp to the UTC offset (seconds)
/// in effect at that instant. The acrophase is a clock time and the IS profile
/// is an hour-of-day profile, so both must be built on LOCAL time: on raw
/// epoch time the peak comes out as the UTC hour (5.5 h out for a UTC+5:30
/// user), and a DST change inside the record shifts real behaviour by an hour
/// against the grid. Resolved per timestamp for that reason. When omitted the
/// machine's local offset at each instant is used, as in `segmentSleep`.
///
/// Returns a RELATIVE-tier metric (phase only). Absent if too little data.
Metric<TempCircadian> tempCircadian(
  List<AdcSample> samples, {
  required String? deviceFamily,
  List<AccelSample>? accel,
  double? motionGate,
  int epochMin = 60,
  int Function(int tsSec)? tzOffsetResolver,
}) {
  const inputs = ['skin_temp_adc', 'device_family'];
  final cal = calibrationFor(_tempCal, deviceFamily);
  if (cal == null) {
    return Metric<TempCircadian>.absent(
      tier: Tier.relative,
      inputs_used: inputs,
      note: unknownFamilyNote(deviceFamily),
    );
  }
  final gate = motionGate ?? cal.motionGate;
  final int Function(int tsSec) tzAt = tzOffsetResolver ??
      (int tsSec) => DateTime.fromMillisecondsSinceEpoch(
            tsSec * 1000,
            isUtc: false,
          ).timeZoneOffset.inSeconds;
  // De-mask: drop invalid + high-motion epochs.
  final ts = <double>[];
  final utcTs = <double>[];
  final adc = <double>[];
  var deMasked = 0;
  for (var i = 0; i < samples.length; i++) {
    final s = samples[i];
    if (!s.valid) continue;
    if (gate != null && accel != null && i < accel.length) {
      final a = accel[i];
      if (a.valid) {
        final mag = math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z);
        if ((mag - 1.0).abs() > gate) {
          deMasked++;
          continue;
        }
      }
    }
    // Local wall-clock ms: everything downstream reads hour-of-day off this.
    ts.add(s.tsMs + tzAt((s.tsMs / 1000).floor()) * 1000.0);
    utcTs.add(s.tsMs);
    adc.add(s.adc);
  }

  if (adc.length < 4) {
    return Metric<TempCircadian>.absent(
      tier: Tier.relative,
      inputs_used:
          gate == null || accel == null ? inputs : [...inputs, 'accel'],
      note: 'too few valid temp epochs for circadian analysis',
    );
  }

  // --- Parametric cosinor (phase only, relative counts) ---
  final tHours = [for (final t in ts) t / 3.6e6]; // ms -> hours
  final cos = cosinor(tHours, adc, periodHours: 24);

  // --- Nonparametric IS/IV/RA/L5/M10 ---
  final np = _nonparam(utcTs, ts, adc, epochMin: epochMin);

  // This metric is the phase. A fit whose zero-amplitude test did not reject
  // has no acrophase, so it is not reported (nor allowed to set confidence);
  // the nonparametric half stands on its own.
  final fit = cos.value?.acrophaseHours == null ? null : cos.value;

  if (fit == null && np == null) {
    return Metric<TempCircadian>.absent(
      tier: Tier.relative,
      inputs_used:
          gate == null || accel == null ? inputs : [...inputs, 'accel'],
      note: 'circadian fit degenerate',
    );
  }

  // Confidence: tie to cosinor R² when present, else a modest np-only value.
  final conf = fit != null ? fit.r2.clamp(0.1, 0.9) : 0.3;
  return Metric<TempCircadian>(
    value: TempCircadian(fit, np, cal.unit),
    confidence: conf,
    tier: Tier.relative,
    inputs_used: gate == null || accel == null ? inputs : [...inputs, 'accel'],
    note: 'RELATIVE skin-temp phase only (no °C/fever/core). Wrist temp is '
        'ANTIPHASE to core; activity-demasked epochs dropped=$deMasked '
        '(gate=${gate == null ? 'none, no accel' : '${gate}g'}). Amplitude '
        'is in ${cal.unit} — never compare it across device families. M10/L5/RA are WITHHELD: the series is '
        'median-centred, so RA divides by a quantity that crosses zero.',
  );
}

/// Witting/van Someren nonparametric circadian statistics. Bins the series into
/// fixed [epochMin]-minute epochs, averages within epoch, then computes IS/IV.
///
/// The chronology (which epoch follows which, for IV and coverage) runs on
/// [utcMs]; the epoch-of-day each epoch contributes to IS is read off
/// [localMs]. Binning the chronology on local time folds the two occurrences
/// of a repeated fall-back hour into one epoch, dropping a step from IV.
CircadianNonparam? _nonparam(
  List<double> utcMs,
  List<double> localMs,
  List<double> adc, {
  required int epochMin,
}) {
  if (utcMs.isEmpty) return null;
  final epochsPerDay = (24 * 60) ~/ epochMin;
  if (epochsPerDay < 5) return null;
  final epochMs = epochMin * 60 * 1000.0;

  // Bin into absolute epoch index (continuous timeline), averaging samples.
  // The UTC grid is shifted by the first sample's offset so its edges fall on
  // local epoch boundaries (offsets change by whole hours).
  final refOffMs = localMs[0] - utcMs[0];
  final sums = <int, double>{};
  final counts = <int, int>{};
  final eodOf = <int, int>{};
  var minBin = 1 << 62, maxBin = -(1 << 62);
  for (var i = 0; i < utcMs.length; i++) {
    final bin = ((utcMs[i] + refOffMs) / epochMs).floor();
    sums[bin] = (sums[bin] ?? 0) + adc[i];
    counts[bin] = (counts[bin] ?? 0) + 1;
    eodOf.putIfAbsent(bin, () => (localMs[i] / epochMs).floor() % epochsPerDay);
    if (bin < minBin) minBin = bin;
    if (bin > maxBin) maxBin = bin;
  }
  // Dense epoch series across the span (gaps left as null -> skipped).
  final series = <double?>[];
  for (var b = minBin; b <= maxBin; b++) {
    series.add(counts.containsKey(b) ? sums[b]! / counts[b]! : null);
  }
  final present = [
    for (final v in series)
      if (v != null) v
  ];
  // <2 days of epochs: with one day every phase bin holds one epoch, so the
  // profile equals the series and IS is a fabricated 1.0.
  if (present.length * epochMin < 2 * 24 * 60) return null;
  final nDays = (series.length / epochsPerDay).ceil();

  final grand = mean(present)!;

  // IV: mean squared first-difference of consecutive present epochs / variance.
  var diffSq = 0.0;
  var diffN = 0;
  for (var i = 1; i < series.length; i++) {
    final a = series[i - 1], b = series[i];
    if (a == null || b == null) continue;
    final d = b - a;
    diffSq += d * d;
    diffN++;
  }
  var varTot = 0.0;
  for (final v in present) {
    final d = v - grand;
    varTot += d * d;
  }
  // A flat/quantized-ADC window has zero total variance and zero
  // consecutive-difference energy — IS and IV are both undefined divisions
  // by zero there, not "perfectly stable" 0.0 readings (matches
  // circadian_np.dart's `if (ssTot == 0) return absent` discipline).
  if (varTot == 0 || diffN == 0) return null;
  final p = present.length;
  final iv = (diffSq / diffN) / (varTot / p);

  // IS: between-day stability. Average each within-day epoch-of-day across days,
  // then variance-of-the-24h-profile / total variance.
  final phaseSum = List<double>.filled(epochsPerDay, 0);
  final phaseN = List<int>.filled(epochsPerDay, 0);
  for (var i = 0; i < series.length; i++) {
    final v = series[i];
    if (v == null) continue;
    final idx = eodOf[minBin + i]!; // local epoch-of-day
    phaseSum[idx] += v;
    phaseN[idx] += 1;
  }
  final profile = <double>[];
  for (var e = 0; e < epochsPerDay; e++) {
    if (phaseN[e] > 0) profile.add(phaseSum[e] / phaseN[e]);
  }
  var profVar = 0.0;
  if (profile.isNotEmpty) {
    // van Someren's IS takes BOTH variances about the GRAND mean. Using the
    // profile's own mean here (which it did until 2026-08-17) minimises profVar
    // by construction, so IS came out biased low whenever epoch-of-day coverage
    // was unbalanced across days — the normal case (per-day bin coverage on real
    // gen4 data runs 14/24 to 24/24).
    for (final v in profile) {
      profVar += (v - grand) * (v - grand);
    }
    // Divide by the FIXED epochsPerDay, not profile.length (the count of
    // hour-of-day bins that happen to have >=1 sample). A phase-locked gap
    // (e.g. charging at the same hour every day, see file header) leaves a
    // bin permanently unpopulated, shrinking profile.length below
    // epochsPerDay and inflating IS by epochsPerDay/profile.length. Matches
    // circadian_np.dart's `p = epochsPerDay` normalization.
    profVar /= epochsPerDay;
  }
  final double is_ = (profVar / (varTot / p)).clamp(0, 1);

  // M10 / L5 / RA are DELIBERATELY NOT COMPUTED. See the file header: the temp
  // series that survives retention is median-centred, so it is signed, and
  // RA's (M10+L5) denominator crosses zero. Restoring them needs an UNCENTRED
  // multi-day series first, not a null guard here.

  return CircadianNonparam(
    interdailyStability: is_,
    intradailyVariability: iv,
    epochsPerDay: epochsPerDay,
    nDays: nDays,
  );
}
