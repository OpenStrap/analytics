// The shortcuts that skip work must not move a result.
import 'dart:math' as math;

import 'package:openstrap_analytics/aggregate.dart';
import 'package:openstrap_analytics/onehz.dart';
import 'package:openstrap_analytics/src/onehz/clinical/hrv_jitter_evidence.dart';
import 'package:test/test.dart';

import '../support/hrv_beats.dart';
import '../support/property.dart' show Rng;

void main() {
  test('jitter evidence from the series start matches the 32-bucket path', () {
    for (var seed = 0; seed < 8; seed++) {
      final beats = hrvSeries(Rng(seed), 900, 1, gapP: seed.isEven ? 0 : .01);
      JitterEvidence run(bool seriesStart) => JitterEvidenceAggregator(
              originMs: hrvOrigin(beats),
              gapAware: true,
              seriesStart: seriesStart)
          .run(beats);
      final a = run(false), b = run(true);
      expect(b.sums.psd, a.sums.psd);
      expect([b.sums.pSum, b.sums.p2Sum, b.sums.segs, b.sums.wsd, b.sums.wsum],
          [a.sums.pSum, a.sums.p2Sum, a.sums.segs, a.sums.wsd, a.sums.wsum]);
      expect(b.refused(), a.refused());
      expect(b.breathingRmssd(), a.breathingRmssd());
    }
  });

  test('workout detection does not depend on input order', () {
    final ts = [for (var i = 0; i < 7200; i++) i];
    final bpm = [for (final t in ts) t > 1000 && t < 3000 ? 150 : 65];
    final gx = [for (final t in ts) math.sin(t.toDouble())];
    final zero = List<double>.filled(ts.length, 0);
    final order = [...ts]..shuffle(math.Random(1));
    String run(List<int> at) => AutoWorkoutDetector.detect(
          hrTs: [for (final i in at) ts[i]],
          hrBpm: [for (final i in at) bpm[i]],
          restingBpm: 60,
          maxBpm: 190,
          motion: AutoWorkoutDetector.motionPoints(
              [for (final i in at) ts[i]],
              [for (final i in at) gx[i]],
              [for (final i in at) zero[i]],
              [for (final i in at) zero[i]]),
        )
            .map((w) => '${w.startSec} ${w.endSec} ${w.avgBpm} ${w.peakBpm}')
            .join(';');
    expect(run(ts), isNotEmpty);
    expect(run(order), run(ts));
  });
}
