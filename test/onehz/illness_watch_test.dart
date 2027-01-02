import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

String _d(int i) =>
    DateTime.utc(2026, 1, 1 + i).toIso8601String().substring(0, 10);

/// 20 ordinary nights, then [last].
List<IllnessWatchDay> _run(AnomalyFeatures last,
    {int nights = 20, bool luteal = false, double tempUnit = 1, int gap = 0}) {
  AnomalyFeatures usual(int i) => AnomalyFeatures(
      rhr: 54 + [0, 2, -2, 1, -1][i % 5] + 0.3,
      hrv: 45,
      temp: (3000 + [0, 15, -15, 8, -8][(i * 2) % 5]) * tempUnit + 0.1,
      resp: 15 + [0.0, .4, -.4, .2, -.2][(i * 3) % 5]);
  return illnessWatch(
    [for (var i = 0; i < nights; i++) _d(i), _d(nights + gap)],
    [for (var i = 0; i < nights; i++) usual(i), last],
    luteal: [for (var i = 0; i < nights; i++) false, luteal],
  );
}

const _sick = AnomalyFeatures(rhr: 62, hrv: 35, temp: 3060, resp: 16.2);

void main() {
  test('temperature, heart rate and breathing up together flag at once', () {
    final out = _run(_sick);
    expect(out.last.flagged, isTrue);
    expect(out.last.drivers.map((d) => d.label),
        unorderedEquals(['temp', 'RHR', 'resp']));
    expect(out.take(20).any((n) => n.flagged), isFalse);
  });

  test('a warm room, temperature alone, never flags', () {
    final n =
        _run(const AnomalyFeatures(rhr: 54, hrv: 45, temp: 3400, resp: 15))
            .last;
    expect(n.score, greaterThan(1));
    expect(n.flagged, isFalse);
  });

  test('a night out, heart rate alone, does not flag', () {
    expect(
        _run(const AnomalyFeatures(rhr: 75, hrv: 20, temp: 3000, resp: 15))
            .last
            .flagged,
        isFalse);
  });

  test('a racing heart on a barely warmer night does not flag', () {
    final n = _run(const AnomalyFeatures(rhr: 75, temp: 3008, resp: 18)).last;
    expect(n.score, greaterThan(1));
    expect(n.flagged, isFalse);
  });

  test('lower than usual never counts as a rise', () {
    final n =
        _run(const AnomalyFeatures(rhr: 45, hrv: 80, temp: 2900, resp: 13))
            .last;
    expect(n.score, 0);
    expect(n.flagged, isFalse);
  });

  test('no temperature, or nothing but temperature, is no answer', () {
    expect(_run(const AnomalyFeatures(rhr: 62, resp: 16.2)).last.score, isNull);
    expect(_run(const AnomalyFeatures(temp: 3060)).last.score, isNull);
    expect(_run(const AnomalyFeatures()).last.score, isNull);
    expect(_run(const AnomalyFeatures(rhr: 62, temp: double.nan)).last.score,
        isNull);
  });

  test('one of heart rate or breathing is enough beside temperature', () {
    expect(
        _run(const AnomalyFeatures(rhr: 62, temp: 3060)).last.flagged, isTrue);
    expect(_run(const AnomalyFeatures(resp: 16.2, temp: 3060)).last.flagged,
        isTrue);
  });

  test('needs 10 nights, inside the last 28 days', () {
    expect(_run(_sick, nights: 9).last.score, isNull);
    expect(_run(_sick, nights: 10).last.score, isNotNull);
    expect(_run(_sick, gap: 30).last.score, isNull);
  });

  test('a night where the cycle explains the warmth is not judged', () {
    expect(_run(_sick, luteal: true).last.score, isNull);
  });

  test('warm cycle nights are no part of what is usual', () {
    // The 14 newest of 24 nights run warm and are marked.
    AnomalyFeatures f(int i) => AnomalyFeatures(
        rhr: 54.3 + i % 3, temp: 3000.1 + 8 * (i % 3) + (i >= 10 ? 90 : 0));
    List<IllnessWatchDay> run(bool marked) => illnessWatch([
          for (var i = 0; i < 25; i++) _d(i)
        ], [
          for (var i = 0; i < 24; i++) f(i),
          const AnomalyFeatures(rhr: 62, temp: 3070),
        ], luteal: [
          for (var i = 0; i < 25; i++) marked && i >= 10 && i < 24
        ]);
    expect(run(true).last.flagged, isTrue);
    expect(run(false).last.flagged, isFalse);
  });

  test('the same night twice counts once', () {
    final days = [
      for (var i = 0; i < 9; i++) ...[_d(i), _d(i)],
      _d(9)
    ];
    final out = illnessWatch(days, [
      for (var i = 0; i < 18; i++)
        AnomalyFeatures(rhr: 54.3 + i % 5, temp: 3000.1 + 8 * (i % 5)),
      _sick,
    ]);
    expect(out.last.score, isNull);
  });

  test('breathing that never moved is not judged', () {
    final out = illnessWatch([
      for (var i = 0; i < 21; i++) _d(i)
    ], [
      for (var i = 0; i < 20; i++)
        AnomalyFeatures(temp: 3000.1 + 8 * (i % 3), resp: 15),
      _sick,
    ]);
    expect(out.last.score, isNull);
  });

  test('lists of different lengths throw', () {
    expect(() => illnessWatch([_d(0)], const []), throwsArgumentError);
    expect(() => illnessWatch([_d(0)], const [_sick], luteal: const []),
        throwsArgumentError);
  });

  test('history that never moves gives no answer', () {
    final out = illnessWatch([
      for (var i = 0; i < 21; i++) _d(i)
    ], [
      for (var i = 0; i < 20; i++)
        const AnomalyFeatures(rhr: 54, temp: 3000, resp: 15),
      _sick,
    ]);
    expect(out.last.score, isNull);
  });
}
