// slidingMedians keeps its old private binary search as an oracle; the
// shared lowerBound must give bit-identical output.
import 'dart:math' as math;
import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/util.dart';

int _oldLb(List<double> s, double v) {
  var lo = 0, hi = s.length;
  while (lo < hi) {
    final mid = lo + (hi - lo) ~/ 2;
    if (s[mid].compareTo(v) < 0) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

List<double> _old(List<double> xs, int h) {
  if (xs.isEmpty) return [];
  final n = xs.length;
  var lo = 0, hi = math.min(n, h + 1);
  final s = <double>[];
  for (var i = lo; i < hi; i++) {
    s.insert(_oldLb(s, xs[i]), xs[i]);
  }
  final out = List<double>.filled(n, 0);
  for (var j = 0; j < n; j++) {
    out[j] = percentileSorted(s, 50)!;
    if (j + 1 == n) break;
    final nl = math.max(0, j + 1 - h), nh = math.min(n, j + 2 + h);
    while (lo < nl) {
      s.removeAt(_oldLb(s, xs[lo]));
      lo++;
    }
    while (hi < nh) {
      s.insert(_oldLb(s, xs[hi]), xs[hi]);
      hi++;
    }
  }
  return out;
}

bool _same(List<double> a, List<double> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].compareTo(b[i]) != 0) return false;
  }
  return true;
}

void main() {
  test('slidingMedians matches old search on edge cases', () {
    final cases = <List<double>>[
      [],
      [1],
      [double.nan, 1, double.nan, 2],
      [double.infinity, double.negativeInfinity, 0.0, -0.0, 0.0, -0.0],
      [-3, -1, -2, 5, 5, 5],
    ];
    for (final c in cases) {
      for (var h = 0; h < 4; h++) {
        expect(_same(slidingMedians(c, h), _old(c, h)), isTrue, reason: '$c $h');
      }
    }
  });

  test('slidingMedians matches old search on seeded random input', () {
    final r = math.Random(7);
    const pool = [double.nan, double.infinity, -0.0, 0.0];
    for (var t = 0; t < 300; t++) {
      final xs = List<double>.generate(r.nextInt(80), (_) {
        final k = r.nextInt(10);
        return k < 2 ? pool[r.nextInt(pool.length)] : (r.nextInt(15) - 7).toDouble();
      });
      final h = r.nextInt(12);
      expect(_same(slidingMedians(xs, h), _old(xs, h)), isTrue, reason: '$xs $h');
    }
  });
}
