import 'package:test/test.dart';
import '../tool/sleep_agreement.dart';

void main() {
  test('overlap uses the longer span and includes the threshold', () {
    expect(
        compareSleep([
          [0, 100, 70, 20, 100, 80],
          [0, 100, 90, 0, 79, 79],
          [0, 100, 95, 0, 100, 75],
        ], .8),
        {
          'included': 2,
          'excluded': 1,
          'shorterSleep': 1,
          'medianSleepDeltaMin': 5,
          'medianAbsoluteSleepDeltaMin': 15,
          'medianWindowDeltaMin': 10,
          'medianResidualDeltaMin': 5,
        });
  });
  test('touching windows give no estimate even at zero threshold', () {
    expect(
        compareSleep([
          [-60, 0, 50, 0, 60, 55]
        ], 0),
        {'included': 0, 'excluded': 1});
  });
  test('equal windows can have different sleep durations', () {
    final result = compareSleep([
      [0, 480, 400, 0, 480, 440]
    ], 1);
    expect(result['medianWindowDeltaMin'], 0);
    expect(result['medianResidualDeltaMin'], 40);
    expect(result['medianSleepDeltaMin'], -40);
  });
  test('rejects missing, non-finite and impossible inputs before filtering',
      () {
    for (final row in [
      [],
      [0, 1, null, 2, 3, 1],
      [0, 1, 2, 2, 3, 1],
      [0, 0, 0, 2, 3, 1],
      [0, 1, 1, 2, 3, double.nan]
    ]) {
      expect(() => compareSleep([row], 1), throwsFormatException);
    }
    expect(() => compareSleep([], double.nan), throwsFormatException);
  });
  test('huge deltas keep the medians finite', () {
    final odd = compareSleep([
      [0, 1e308, 1e308, 0, 1e308, 0]
    ], 1);
    expect(odd['medianSleepDeltaMin'], 1e308);
    expect(odd['medianResidualDeltaMin'], -1e308);
    final even = compareSleep([
      [0, 1e308, 1e308, 0, 1e308, 0],
      [0, 1e308, 1e308, 0, 1e308, 0]
    ], 1);
    expect(even['medianSleepDeltaMin'], 1e308);
    expect(even['medianAbsoluteSleepDeltaMin'], 1e308);
  });
}
