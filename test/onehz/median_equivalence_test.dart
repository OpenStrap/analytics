import 'dart:math' as math;
import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

// Independent sorted-neighbor oracle for a short window below the ACF floor
// sample count. No dropped pair may be bridged after rejecting an interval.
double? reference(List<double> rr) {
  var sum = 0.0, pairs = 0;
  var last = -2;
  for (var i = 0; i < rr.length; i++) {
    final v = <double>[
      for (var k = math.max(i - 2, 0); k <= math.min(i + 2, rr.length - 1); k++)
        if (k != i) rr[k]
    ]..sort();
    final j = v.length ~/ 2;
    final m = v.length.isOdd ? v[j] : v[j - 1] + (v[j] - v[j - 1]) * 0.5;
    if ((rr[i] - m).abs() / m > 0.2) continue;
    if (i == last + 1) {
      final d = rr[i] - rr[last];
      sum += d * d;
      pairs++;
    }
    last = i;
  }
  return pairs < 20 ? null : math.sqrt(sum / pairs);
}

void main() {
  test('interior medians match sorted neighbors across ties and cutoff edges',
      () {
    const values = [800.0, 900.25, 1000.0, 1200.0, 1200.00001];
    const start = 1700000000;
    for (final a in values) {
      for (final b in values) {
        for (final c in values) {
          for (final d in values) {
            final rr = List<double>.filled(29, 1000);
            rr[11] = a;
            rr[12] = b;
            rr[14] = c;
            rr[15] = d;
            var t = start * 1000.0;
            final ts = [for (final x in rr) t += x];
            final result = sleepSessionRmssdDetail(rr, ts,
                startSec: start, endSec: start + 300);
            expect(result.value?.rmssd, reference(rr), reason: '$a $b $c $d');
          }
        }
      }
    }
  });
}
