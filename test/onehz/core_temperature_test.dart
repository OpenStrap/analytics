import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

List<double?> _flat(double hr, int n) => List<double?>.filled(n, hr);

void main() {
  group('coreTemperatureFromHr', () {
    test('first step matches the published equations worked by hand', () {
      const v = 0.022 * 0.022;
      const cv = 2 * -4.5714 * 37.1 + 384.4286;
      const k = v * cv / (cv * cv * v + 18.88 * 18.88);
      const expected = 37.1 +
          k * (100 - (-4.5714 * 37.1 * 37.1 + 384.4286 * 37.1 - 7887.1));
      final m = coreTemperatureFromHr(_flat(100, 10));
      expect(expected, greaterThan(37.1));
      expect(m.value!.seriesC.first, closeTo(expected, 1e-9));
      expect(m.tier, Tier.estimate);
    });

    test('resting heart rate stays near normal', () {
      final r = coreTemperatureFromHr(_flat(60, 30)).value!;
      expect(r.seriesC, hasLength(30));
      expect(r.seriesC, everyElement(inInclusiveRange(36.5, 37.5)));
      expect(r.minutesUsed, 30);
    });

    test('a hard hold warms steadily', () {
      final ramp = [for (var i = 0; i < 10; i++) 70.0 + 10 * i];
      final r = coreTemperatureFromHr([...ramp, ..._flat(170, 40)]).value!;
      expect(r.endC, inExclusiveRange(38.0, 40.5));
      for (var i = 11; i < 50; i++) {
        expect(r.seriesC[i]!, greaterThanOrEqualTo(r.seriesC[i - 1]!));
      }
      expect(r.peakC, r.endC);
      expect(r.peakMinute, 49);
    });

    test('peak is found before a cool-down', () {
      final r =
          coreTemperatureFromHr([..._flat(170, 40), ..._flat(80, 30)]).value!;
      expect(r.peakMinute, 39);
      expect(r.endC, lessThan(r.peakC));
    });

    test('missing and implausible minutes carry the estimate', () {
      final hr = _flat(150, 30);
      hr[10] = null;
      hr[11] = 0;
      hr[12] = 300;
      hr[13] = double.nan;
      final r = coreTemperatureFromHr(hr).value!;
      expect(r.seriesC.sublist(10, 14), everyElement(r.seriesC[9]));
      expect(r.minutesUsed, 26);
      // Variance grew over the gap, so the next observation moves it more.
      final whole = coreTemperatureFromHr(_flat(150, 30)).value!;
      expect(r.seriesC[14]! - r.seriesC[13]!,
          greaterThan(whole.seriesC[10]! - whole.seriesC[9]!));
    });

    test('absent without enough heart rate', () {
      expect(coreTemperatureFromHr(const []).present, isFalse);
      expect(coreTemperatureFromHr(List.filled(30, null)).present, isFalse);
      expect(coreTemperatureFromHr(_flat(120, 9)).present, isFalse);
      expect(coreTemperatureFromHr(_flat(120, 10)).present, isTrue);
    });

    test('five missing minutes in a row pass, six do not', () {
      List<double?> gap(int n) =>
          [..._flat(120, 15), ..._none(n), ..._flat(120, 15)];
      expect(coreTemperatureFromHr(gap(5)).present, isTrue);
      expect(coreTemperatureFromHr(gap(6)).present, isFalse);
    });
  });
}

List<double?> _none(int n) => List<double?>.filled(n, null);
