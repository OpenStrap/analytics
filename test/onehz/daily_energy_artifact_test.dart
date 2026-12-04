// Issue #111: hours of HR above the flex gate must not bill an impossible day.
// Inputs are SYNTHETIC (made-up profile, constant HR), not any user's data.
import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/workout/calories.dart';

void main() {
  const p = WorkoutUserProfile(
      weightKg: 80, heightCm: 180, age: 35, sex: 'male');
  // gate = 55 + 0.4 * (183.5 - 55) = 106.4 bpm
  Map<String, double>? day(List<double> hr) {
    final e = Calories.dailyEnergy(hr,
        profile: p, hrmax: 183.5, restingHr: 55, dayMinutes: 1440);
    return e == null ? null : {'total': e.total, 'active': e.active};
  }

  List<double> hours(double bpm, int h) => List.filled(h * 60, bpm);

  test('14 h at 130 bpm abstains instead of billing ~10,700 kcal', () {
    expect(day(hours(130, 14)), isNull);
  });
  test('14 h at 115 bpm abstains', () {
    expect(day(hours(115, 14)), isNull);
  });
  test('plausible ski day (6 h at 125, 8 h at 80) still bills', () {
    final d = day([...hours(125, 6), ...hours(80, 8)])!;
    expect(d['total'], inInclusiveRange(4000, 7000));
  });
  test('quiet day below the gate unchanged', () {
    expect(day(hours(100, 14))!['active'], 0);
  });
  test('a short window is judged by the same daily ceiling', () {
    final e = Calories.dailyEnergy(hours(130, 1),
        profile: p, hrmax: 183.5, restingHr: 55, dayMinutes: 60);
    expect(e, isNotNull);
  });
}
