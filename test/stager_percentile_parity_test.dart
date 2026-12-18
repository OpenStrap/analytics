import 'dart:math' as math;
import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/util.dart';

// the old hand-written copy from advanced_stager, kept as oracle
double _old(List<double> v, double pct) {
  final n = v.length;
  if (n == 0) return 0;
  if (n == 1) return v[0];
  final position = (pct / 100.0) * (n - 1);
  final lower = position.toInt();
  final upper = math.min(lower + 1, n - 1);
  final frac = position - lower;
  return v[lower] + frac * (v[upper] - v[lower]);
}

void main() {
  test('percentileSorted matches old stager copy', () {
    final rng = math.Random(7);
    final pcts = [0.0, 5, 10, 15, 25, 33.3, 50, 75, 85, 90, 95, 100];
    for (var i = 0; i < 500; i++) {
      final n = 1 + rng.nextInt(60);
      final v = [for (var j = 0; j < n; j++) rng.nextDouble() * 200 - 20]..sort();
      for (final p in pcts) {
        expect(percentileSorted(v, p.toDouble()), closeTo(_old(v, p.toDouble()), 1e-9));
      }
    }
    expect(percentileSorted([4.0], 50), _old([4.0], 50));
    expect(percentileSorted([1.0, 1.0, 1.0], 30), 1.0);
  });
}
