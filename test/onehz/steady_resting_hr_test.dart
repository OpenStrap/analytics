// A raised night must not erase an ordinary day (edge#471).
import 'package:test/test.dart';
import 'package:openstrap_analytics/onehz.dart';

void main() {
  // 16 h awake at ~78 bpm with an hour's walk at ~100, max HR 185.
  final day = [
    for (var i = 0; i < 900; i++) 78.0,
    for (var i = 0; i < 60; i++) 100.0,
  ];
  double strainAt(double? rhr, double quiet) => strainScoreFromSeries(day,
          restingHr: rhr,
          maxHr: 185,
          quietHrr: quiet,
          sex: Sex.male,
          quietSettled: true)
      .value!;

  test('quiet level measured at rhr 55, day scored at 58: 0.0 without the fix',
      () {
    final quiet = dailyQuietWakingHrr(day, restingHr: 55, maxHr: 185)!;
    expect(strainAt(55, quiet), greaterThan(2.0));
    expect(strainAt(58, quiet), 0.0); // the bug
  });

  test('steadyRestingHr keeps the day on the nights the level came from', () {
    final quiet = dailyQuietWakingHrr(day, restingHr: 55, maxHr: 185)!;
    final rhr = steadyRestingHr(58, List.filled(28, 55.0));
    expect(rhr, 55);
    expect(strainAt(rhr, quiet), strainAt(55, quiet));
  });

  test('cold start falls back to today, and nothing at all is null', () {
    expect(steadyRestingHr(58, [55, 55]), 58);
    expect(steadyRestingHr(null, const []), isNull);
    expect(steadyRestingHr(58, [55, double.nan, 0, 56, 54]), 55);
  });
}
