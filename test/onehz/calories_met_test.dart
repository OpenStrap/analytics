import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

void main() {
  test('only what a minute has above 1.5 MET is activity', () {
    expect(Calories.activeMetMinutes([0.9, 1.5, 2.5, 4.0]), closeTo(3.5, 1e-9));
    expect(Calories.activeMetMinutes(const []), 0);
    expect(
        Calories.activeMetMinutes([2.5, double.nan, double.infinity]), 1.0);
  });

  test('100 active MET-minutes at 70 kg are 122.5 kcal', () {
    expect(Calories.activeKcalFromMetMinutes(100, 70), closeTo(122.5, 1e-9));
  });

  test('no weight, no energy', () {
    expect(Calories.activeKcalFromMetMinutes(100, null), isNull);
    expect(Calories.activeKcalFromMetMinutes(100, 0), isNull);
    for (final bad in [-1.0, double.nan, double.infinity]) {
      expect(Calories.activeKcalFromMetMinutes(bad, 70), isNull);
    }
  });
}
