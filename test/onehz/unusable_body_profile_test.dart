// A non-positive / non-finite weight, height or age is an absent input: it must
// not be silently priced as 70 kg / 170 cm / 30 y and reported as real.
import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/workout/calories.dart';

void main() {
  const bad = WorkoutUserProfile(weightKg: 0, heightCm: 0, age: 0);

  test('estimateBoutCalories flags an unusable body profile', () {
    final ts = [for (var i = 0; i < 60; i++) 1000 + i];
    final hr = List<double>.filled(60, 150);
    final r = Calories.estimateBoutCalories(ts, hr,
        profile: bad, hrmax: 190, restingHr: 55);
    final ok = Calories.estimateBoutCalories(ts, hr,
        profile: const WorkoutUserProfile(), hrmax: 190, restingHr: 55);
    expect(r.usedDefaultAnchors, isTrue);
    expect(ok.usedDefaultAnchors, isFalse);
    // real anchors survive the body fallback
    expect(r.kcal, closeTo(ok.kcal, 1e-9));
  });

  test('dailyEnergy abstains on an unusable body profile', () {
    final hr = List<double>.filled(60, 120);
    final r = Calories.dailyEnergy(hr,
        profile: const WorkoutUserProfile(weightKg: double.nan),
        hrmax: 190,
        restingHr: 55,
        dayMinutes: 1440);
    expect(r, isNull);
  });
}
