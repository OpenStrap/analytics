// WORKOUT: estimated core body temperature from per-minute heart rate.
//
// METHOD: Buller MJ et al. 2013, "Estimation of human core temperature from
// sequential heart rate observations", Physiological Measurement
// 34(7):781-798. An extended Kalman filter with one heart-rate observation per
// minute. Published constants, used unchanged:
//   start          CT0 = 37.1 C, v0 = 0
//   time update    CT- = CT, v- = v + gamma^2, gamma = 0.022
//   observation    HR = a*CT^2 + b*CT + c, sd sigma = 18.88 bpm
//                  a = -4.5714, b = 384.4286, c = -7887.1
//
// HONESTY: heart rate is the only input, so anything else that raises it
// (caffeine, stress, a sensor locked to cadence) reads as heat. Every series
// starts at 37.1 C, whatever the true value was. Tier ESTIMATE.

import '../types.dart';

const double _startC = 37.1;
const double _gamma = 0.022;
const double _sigma = 18.88;
const double _a = -4.5714;
const double _b = 384.4286;
const double _c = -7887.1;

// Input gates. Not from the paper.
const double _minHr = 30;
const double _maxHr = 230;
const int _minValidMinutes = 10;
const int _maxMissingRun = 5;

class CoreTemperature {
  /// One estimate per input minute; a missing minute holds the carried value.
  final List<double?> seriesC;
  final double peakC;

  /// Index into [seriesC] of the first minute at [peakC].
  final int peakMinute;
  final double endC;

  /// Minutes with a usable heart rate.
  final int minutesUsed;

  const CoreTemperature({
    required this.seriesC,
    required this.peakC,
    required this.peakMinute,
    required this.endC,
    required this.minutesUsed,
  });
}

/// Core temperature estimate from [hrPerMinute], one slot per elapsed minute.
///
/// A null, non-finite or implausible minute (outside 30..230 bpm) grows the
/// variance and adds no observation. Absent under 10 usable minutes, or when
/// more than 5 minutes in a row are missing.
Metric<CoreTemperature> coreTemperatureFromHr(List<double?> hrPerMinute) {
  const inputs = ['workout_hr'];
  Metric<CoreTemperature> absent(String note) =>
      Metric.absent(tier: Tier.estimate, inputs_used: inputs, note: note);

  var ct = _startC;
  var v = 0.0;
  var used = 0;
  var missing = 0;
  var peak = double.negativeInfinity;
  var peakMinute = 0;
  final series = <double?>[];
  for (final hr in hrPerMinute) {
    v += _gamma * _gamma;
    // NaN fails both comparisons, so it lands in the missing branch.
    if (hr != null && hr >= _minHr && hr <= _maxHr) {
      final cv = 2 * _a * ct + _b;
      final k = v * cv / (cv * cv * v + _sigma * _sigma);
      ct += k * (hr - (_a * ct * ct + _b * ct + _c));
      v *= 1 - k * cv;
      used++;
      missing = 0;
    } else if (++missing > _maxMissingRun) {
      return absent('more than $_maxMissingRun minutes in a row without '
          'heart rate');
    }
    if (ct > peak) {
      peak = ct;
      peakMinute = series.length;
    }
    series.add(ct);
  }
  if (used < _minValidMinutes) {
    return absent('$used minutes of heart rate, need $_minValidMinutes');
  }
  return Metric(
    value: CoreTemperature(
      seriesC: series,
      peakC: peak,
      peakMinute: peakMinute,
      endC: ct,
      minutesUsed: used,
    ),
    confidence: 0.4,
    tier: Tier.estimate,
    inputs_used: inputs,
    note: 'estimated from heart rate alone; reported error of the method is '
        'about 0.3 to 0.6 C',
  );
}
