import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

const _now = 1800000000;
const _day = 86400;

({int tsSec, double vo2max}) _e(int daysAgo, double v) =>
    (tsSec: _now - daysAgo * _day, vo2max: v);

void main() {
  group('vo2maxStanding', () {
    test('abstains below three estimates', () {
      final m = vo2maxStanding([_e(1, 40), _e(2, 42)], nowSec: _now);
      expect(m.present, isFalse);
      expect(m.note, 'need_estimates:have=2,need=3');
    });

    test('median of the newest five, ignoring older ones', () {
      final m = vo2maxStanding([
        _e(1, 40), _e(3, 44), _e(5, 42), _e(7, 60), _e(9, 41), //
        _e(11, 10), // sixth, not used
      ], nowSec: _now);
      expect(m.value!.n, 5);
      expect(m.value!.vo2max, 42);
    });

    test('drops estimates outside the window, in the future or non-finite', () {
      final m = vo2maxStanding([
        _e(1, 40), _e(2, 41), _e(100, 50), _e(-1, 70),
        (tsSec: _now - 3 * _day, vo2max: double.nan),
      ], nowSec: _now);
      expect(m.present, isFalse);
      expect(m.note, 'need_estimates:have=2,need=3');
    });

    test('even count takes the mean of the middle two', () {
      final m = vo2maxStanding(
          [_e(1, 40), _e(2, 42), _e(3, 44), _e(4, 50)], nowSec: _now);
      expect(m.value!.vo2max, 43);
    });
  });

  group('fitnessAge', () {
    test('a decade mean lands on that decade midpoint', () {
      expect(fitnessAge(vo2max: 47.2, sex: 'm').value!.ageYears,
          closeTo(44.5, 1e-9));
      expect(fitnessAge(vo2max: 34.4, sex: 'f').value!.ageYears,
          closeTo(54.5, 1e-9));
    });

    test('interpolates between decades', () {
      // men 49.1 (34.5) .. 47.2 (44.5): halfway is 48.15 -> 39.5
      expect(fitnessAge(vo2max: 48.15, sex: 'm').value!.ageYears,
          closeTo(39.5, 1e-9));
    });

    test('clamps beyond the table and says so', () {
      final hi = fitnessAge(vo2max: 70, sex: 'm').value!;
      expect((hi.ageYears, hi.clamped), (24.5, true));
      final lo = fitnessAge(vo2max: 20, sex: 'f').value!;
      expect((lo.ageYears, lo.clamped), (74.5, true));
    });

    test('abstains without a known sex or a usable VO2max', () {
      expect(fitnessAge(vo2max: 40, sex: null).present, isFalse);
      expect(fitnessAge(vo2max: 40, sex: 'x').present, isFalse);
      expect(fitnessAge(vo2max: 0, sex: 'm').present, isFalse);
      expect(fitnessAge(vo2max: double.nan, sex: 'm').present, isFalse);
    });

    test('confidence never exceeds the input or the ceiling', () {
      expect(
          fitnessAge(vo2max: 40, sex: 'm', vo2maxConfidence: 0.3).confidence,
          0.3);
      expect(
          fitnessAge(vo2max: 40, sex: 'm', vo2maxConfidence: 0.9).confidence,
          0.5);
    });
  });
}
