// RR BEAT TIMES KEEP THEIR SUB-SECOND PART.
//
// segmentSleep used to round every beat-end time to whole seconds before the
// staging handed it to the HRV/LF-HF features. At ~1 beat per second that is up
// to +/-500 ms of timing jitter per beat, which a Lomb-Scargle LF/HF (computed
// on beat times) reads as broadband noise. RrTs now carries the native time.

import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:openstrap_analytics/onehz.dart';

void main() {
  test('RrTs falls back to whole seconds when no native time is given', () {
    expect(const RrTs(5, 900).tsMs, 5000.0);
    expect(const RrTs(5, 900, tsMs: 5123.0).tsMs, 5123.0);
    expect(const RrTs(5, 900, tsMs: 5123.0).ts, 5);
  });

  test('whole-second beat times flatten an LF-dominant LF/HF', () {
    // 180 s of beats (the REM feature window) with a strong 0.1 Hz and a weak
    // 0.25 Hz modulation, deterministic.
    final beats = <double>[];
    final exact = <double>[];
    var t = 0.37;
    while (t < 180.0) {
      final rr = 950.0 +
          60.0 * math.sin(2 * math.pi * 0.1 * t) +
          20.0 * math.sin(2 * math.pi * 0.25 * t);
      t += rr / 1000.0;
      beats.add(rr);
      exact.add(t);
    }
    final rounded = [for (final x in exact) x.roundToDouble()];
    final seam = List<bool>.filled(beats.length, false);
    final a = remFeaturesFromBeats(beats, exact, seam).lfhf!;
    final b = remFeaturesFromBeats(beats, rounded, seam).lfhf!;
    // The rounding loses LF/HF contrast, which is the REM feature's signal.
    expect(a, greaterThan(b));
  });
}
