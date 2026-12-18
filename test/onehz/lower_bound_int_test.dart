import 'dart:math';

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

// old hand-rolled copy, kept as the oracle
int _old(List<int> xs, int target) {
  var lo = 0, hi = xs.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (xs[mid] < target) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

void main() {
  test('edge cases', () {
    expect(lowerBoundInt([], 5), 0);
    expect(lowerBoundInt([3], 3), 0);
    expect(lowerBoundInt([3], 4), 1);
    expect(lowerBoundInt([1, 2, 2, 2, 5], 2), 1);
    expect(lowerBoundInt([1, 2, 5], 9), 3);
    expect(lowerBoundInt([-4, -2, 0], -3), 1);
  });

  test('matches old copy on seeded random input', () {
    final r = Random(7);
    for (var i = 0; i < 500; i++) {
      final a = List.generate(r.nextInt(40), (_) => r.nextInt(30) - 10)..sort();
      for (var v = -12; v < 22; v++) {
        expect(lowerBoundInt(a, v), _old(a, v));
      }
    }
  });
}
