import 'dart:math' as math;
import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/util.dart';

// old hand-rolled helpers, kept as the oracle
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

void _oldIns(List<double> s, double v) => s.insert(_oldLb(s, v), v);
void _oldRem(List<double> s, double v) => s.removeAt(_oldLb(s, v));

void main() {
  test('lowerBound insert/removeAt matches old helpers', () {
    final rnd = math.Random(7);
    final special = [double.nan, double.infinity, double.negativeInfinity, -0.0, 0.0, 1.0, -1.0];
    for (var t = 0; t < 400; t++) {
      final n = rnd.nextInt(60);
      final vals = List<double>.generate(
          n, (_) => rnd.nextInt(5) == 0 ? special[rnd.nextInt(special.length)] : (rnd.nextInt(40) - 20) / 4);
      final a = <double>[], b = <double>[];
      for (final v in vals) {
        _oldIns(a, v);
        b.insert(lowerBound(b, v), v);
        expect(b.map((x) => x.toString()).toList(), a.map((x) => x.toString()).toList());
      }
      final order = [...vals]..shuffle(rnd);
      for (final v in order) {
        _oldRem(a, v);
        b.removeAt(lowerBound(b, v));
        expect(b.map((x) => x.toString()).toList(), a.map((x) => x.toString()).toList());
      }
      expect(b, isEmpty);
    }
  });
}
