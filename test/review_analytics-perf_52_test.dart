import 'dart:math' as math;

import 'package:openstrap_analytics/src/onehz/util.dart';
import 'package:test/test.dart';

List<double> _old(List<double> xs, int win) {
  final n = xs.length, half = win ~/ 2;
  final out = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final buf = <double>[];
    for (var k = (i - half).clamp(0, n); k < (i + half + 1).clamp(0, n); k++) {
      if (xs[k].isFinite && xs[k] > 0) buf.add(xs[k]);
    }
    out[i] = buf.isEmpty ? 0 : (median(buf) ?? 0);
  }
  return out;
}

void main() {
  test('slidingMediansValidOnly matches the per-window sort', () {
    final r = math.Random(7);
    final xs = [
      for (var i = 0; i < 800; i++)
        r.nextInt(10) == 0 ? (r.nextBool() ? 0.0 : double.nan) : 40 + r.nextDouble() * 60,
    ];
    for (final win in [1, 2, 31, 300]) {
      expect(slidingMediansValidOnly(xs, win), _old(xs, win));
    }
  });
}
