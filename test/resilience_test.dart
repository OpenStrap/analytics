import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

/// 20 readings round 40 ms; the first [low] sit well under it, the next [high]
/// well over.
List<double> awake({int low = 0, int high = 0}) => [
      for (var i = 0; i < 20; i++)
        i < low
            ? 30
            : i < low + high
                ? 50
                : 40
    ];

ResilienceDay day(
  int d, {
  List<double>? readings,
  double? asleep = 7,
  double efficiency = 0.87,
  double? deep = 1.8,
  double rem = 1.3,
  double? hrv = 50,
  double rhr = 55,
  double settled = 2.7,
}) =>
    ResilienceDay(
      day: d,
      daytimeRmssdMs: readings ?? awake(),
      asleepHours: asleep,
      efficiency: efficiency,
      deepHours: deep,
      remHours: rem,
      nightRmssdMs: hrv,
      restingHr: rhr,
      settledHrHours: settled,
    );

void main() {
  List<ResilienceDay> run(int n, ResilienceDay Function(int) f) =>
      [for (var i = 0; i < n; i++) f(i)];

  test('ordinary nights and steady days add nothing', () {
    final r = resilience(run(20, day)).value!;
    expect(r.recovery, closeTo(0, 1e-9));
    expect(r.stressed, 0);
    expect(r.calm, 0);
    expect(r.score, closeTo(18.5, 1e-9));
    expect(r.level, ResilienceLevel.low);
    expect(r.withinLevel, closeTo(18.5 / 30, 1e-9));
    expect(r.days, hasLength(14));
  });

  test('shares and score on a known mix', () {
    final r = resilience(
        run(20, (d) => day(d, readings: awake(low: 8, high: 5)))).value!;
    expect(r.stressed, closeTo(0.4, 1e-9));
    expect(r.calm, closeTo(0.25, 1e-9));
    expect(r.score, closeTo(18.5 + 16 + 5, 1e-9));
    expect(r.level, ResilienceLevel.fair);
  });

  test('each night signal moves it the right way', () {
    double last(ResilienceDay Function(int) today) => resilience(
            [...run(19, (d) => day(d, readings: awake(low: 8))), today(19)])
        .value!
        .score;
    final usual = last((d) => day(d, readings: awake(low: 8)));
    ResilienceDay Function(int) w(ResilienceDay Function(int, List<double>) f) =>
        (d) => f(d, awake(low: 8));
    expect(last(w((d, r) => day(d, readings: r, asleep: 8.5))),
        greaterThan(usual));
    expect(last(w((d, r) => day(d, readings: r, efficiency: 0.7))),
        lessThan(usual));
    expect(last(w((d, r) => day(d, readings: r, deep: 0.5))), lessThan(usual));
    expect(last(w((d, r) => day(d, readings: r, hrv: 35))), lessThan(usual));
    expect(last(w((d, r) => day(d, readings: r, rhr: 62))), lessThan(usual));
    expect(
        last(w((d, r) => day(d, readings: r, settled: 5))), greaterThan(usual));
  });

  test('a worse night never scores better, however bad', () {
    double at(double h) => resilience(run(20,
            (d) => day(d, readings: awake(low: 20), asleep: h, efficiency: .2)))
        .value!
        .recovery;
    for (var h = 7.0; h > 0.5; h -= 0.5) {
      expect(at(h - 0.5), lessThanOrEqualTo(at(h)), reason: '$h h');
    }
  });

  test('newer days count for more', () {
    double withBadDay(int bad) => resilience(
            run(20, (d) => day(d, asleep: d == bad ? 4 : 7)))
        .value!
        .recovery;
    expect(withBadDay(19), lessThan(withBadDay(7)));
  });

  test('levels at their limits', () {
    // All stressed = 40 points, the rest comes from the length of the night.
    ResilienceLevel at(double asleep) => resilience([
          ...run(19, (d) => day(d, readings: awake(low: 8), asleep: asleep)),
          day(19, readings: awake(low: 8), asleep: asleep),
        ]).value!.level;
    expect(at(5.5), ResilienceLevel.low);
    expect(at(7), ResilienceLevel.fair);
    expect(at(9), ResilienceLevel.good);
  });

  test('a day missing any part is left out, and too few is no answer', () {
    final holes = run(20, (d) => d.isEven ? day(d) : day(d, deep: null));
    expect(resilience(holes).value!.days, hasLength(7));

    final few = run(20, (d) => d % 3 == 0 ? day(d) : day(d, hrv: null));
    final m = resilience(few);
    expect(m.value, isNull);
    expect(m.confidence, 0);
    expect(m.note, startsWith('need_baseline:have='));
    expect(resilience(const []).value, isNull);
  });

  test('a day with under an hour of readings is not read', () {
    final thin = run(20, (d) => day(d, readings: awake().sublist(0, 11)));
    expect(resilience(thin).value, isNull);
  });

  test('a gap in the calendar is not closed up', () {
    final away = [...run(12, day), day(30)];
    expect(resilience(away).note, 'need_baseline:have=1,need=7');
  });

  test('thin days do not move the daytime normal', () {
    final full = run(30, day);
    final thin = [
      for (final d in full)
        d.day < 16 && d.day.isOdd
            ? day(d.day, readings: List.filled(5, 90))
            : d,
    ];
    final r = resilience(thin).value!;
    expect(r.stressed, 0);
    expect(r.calm, 0);
  });

  test('days too old to matter do not matter, order does', () {
    final all = run(120, (d) => day(d, asleep: 6 + (d % 4) / 2, hrv: 45.0 + d % 7));
    final old = [for (final d in all) d.day < 40 ? day(d.day, hrv: 20) : d];
    expect(resilience(old).value!.toJson(), resilience(all).value!.toJson());
    expect(() => resilience(all.reversed.toList()), throwsArgumentError);
  });

  group('settledHours', () {
    double? of(double Function(int s) hr, {int step = 1}) {
      final ts = [for (var s = 0; s < 8 * 3600; s += step) s];
      return settledHours(
          hr: [for (final s in ts) hr(s)],
          tsSec: ts,
          onsetSec: 0,
          wakeSec: 8 * 3600);
    }

    test('finds the low, not a single odd stretch', () {
      double v(int s) => 50 + (s - 3 * 3600).abs() / 1800;
      expect(of(v), closeTo(5, 0.1));
      // five minutes of nonsense near waking
      expect(of((s) => s >= 27000 && s < 27300 ? 45 : v(s)), closeTo(5, 0.1));
    });

    test('moves with the low', () {
      expect(of((s) => 50 + (s - 6 * 3600).abs() / 1800), closeTo(2, 0.1));
    });

    test('single seconds in a gap are not the low', () {
      const stray = {21600, 21900, 22200, 22500};
      expect(
          of((s) => s >= 5 * 3600 && s < 7 * 3600
              ? (stray.contains(s) ? 40 : 0)
              : 50 + (s - 3 * 3600).abs() / 1800),
          closeTo(5, 0.1));
    });

    test('a few beats alone in a gap are not the low', () {
      expect(
          of((s) => s > 5 * 3600 && s < 7 * 3600
              ? (s >= 21600 && s < 21900 ? 40 : 0)
              : 50 + (s - 3 * 3600).abs() / 1800),
          closeTo(5, 0.1));
    });

    test('absent when most of the night has no heart rate', () {
      expect(of((s) => s < 4 * 3600 ? 55 : 0), isNull);
      expect(of((_) => 55, step: 2), isNull);
    });
  });
}
