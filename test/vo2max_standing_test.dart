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
    test('the average person of that age and sex gets their own age', () {
      // men 40-49 mean 47.2 sits at 44.5
      expect(fitnessAge(vo2max: 47.2, ageYears: 45, sex: 'm').value!.ageYears,
          closeTo(45 - (47.2 - 47.0) * 0.434, 0.05));
    });

    test('a MET above average is about 1.5 years younger', () {
      final avg = fitnessAge(vo2max: 47.2, ageYears: 44, sex: 'm').value!;
      final fit = fitnessAge(vo2max: 50.7, ageYears: 44, sex: 'm').value!;
      expect(avg.ageYears - fit.ageYears, closeTo(1.52, 0.01));
    });

    test('an ordinary 18-year-old stays within a few years of 18', () {
      for (final v in [60.0, 54.0, 50.0, 46.0, 42.0]) {
        final a = fitnessAge(vo2max: v, ageYears: 18, sex: 'm').value!.ageYears;
        expect(a, inInclusiveRange(18, 24), reason: 'vo2max $v');
      }
    });

    test('floored at 18 and says so', () {
      final f = fitnessAge(vo2max: 80, ageYears: 18, sex: 'm').value!;
      expect((f.ageYears, f.clamped), (18.0, true));
    });

    test('abstains without a known age, sex or a usable VO2max', () {
      expect(fitnessAge(vo2max: 40, ageYears: 30, sex: null).present, isFalse);
      expect(fitnessAge(vo2max: 40, ageYears: 30, sex: 'x').present, isFalse);
      expect(fitnessAge(vo2max: 40, ageYears: null, sex: 'm').present, isFalse);
      expect(fitnessAge(vo2max: 40, ageYears: 12, sex: 'm').present, isFalse);
      expect(fitnessAge(vo2max: 0, ageYears: 30, sex: 'm').present, isFalse);
      expect(
          fitnessAge(vo2max: double.nan, ageYears: 30, sex: 'm').present, isFalse);
    });

    test('confidence never exceeds the input or the ceiling', () {
      expect(
          fitnessAge(vo2max: 40, ageYears: 30, sex: 'm', vo2maxConfidence: 0.3)
              .confidence,
          0.3);
      expect(
          fitnessAge(vo2max: 40, ageYears: 30, sex: 'm', vo2maxConfidence: 0.9)
              .confidence,
          0.5);
    });
  });
}
