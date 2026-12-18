// The `<` lower-bound copies in resp_rate / epoch_rows / cardio_stager are
// replaced by util.lowerBound; the old loop stays here as the oracle.
import 'dart:math' as math;
import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/util.dart';

int _old(List<double> a, double v) {
  var lo = 0, hi = a.length;
  while (lo < hi) {
    final m = (lo + hi) >> 1;
    if (a[m] < v) {
      lo = m + 1;
    } else {
      hi = m;
    }
  }
  return lo;
}

void main() {
  test('edges', () {
    expect(lowerBound(<double>[], 5), _old(<double>[], 5));
    for (final v in [-1.0, 1.0, 2.0, 3.0, double.infinity, double.negativeInfinity]) {
      expect(lowerBound([2.0], v), _old([2.0], v));
      expect(lowerBound([1.0, 2.0, 2.0, 2.0, 3.0], v),
          _old([1.0, 2.0, 2.0, 2.0, 3.0], v));
    }
  });

  test('seeded random, ties at the boundary', () {
    final r = math.Random(7);
    for (var k = 0; k < 400; k++) {
      final n = r.nextInt(60);
      final a = List<double>.generate(n, (_) => (r.nextInt(40) * 1000.0)..toDouble())
        ..sort();
      for (var q = 0; q < 20; q++) {
        final v = r.nextInt(42) * 1000.0 + (r.nextBool() ? 0.001 : -150000.0);
        expect(lowerBound(a, v), _old(a, v));
        final t = a.isEmpty ? 0.0 : a[r.nextInt(a.length)];
        expect(lowerBound(a, t), _old(a, t));
      }
    }
  });
}
