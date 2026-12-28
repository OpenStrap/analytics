import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

BestEffort _e(double d, double t) => BestEffort(distanceM: d, timeSec: t);

/// 1 Hz cumulative track from one speed (m/s) per second.
(List<double>, List<double>) _track(List<double> speeds) {
  final t = [0.0], d = [0.0];
  for (final v in speeds) {
    t.add(t.last + 1);
    d.add(d.last + v);
  }
  return (t, d);
}

void main() {
  group('bestEfforts', () {
    test('steady run interpolates and skips distances not covered', () {
      final (t, d) = _track(List.filled(300, 3.7)); // 1110 m
      final r = bestEfforts(t, d);
      expect(r.map((e) => e.distanceM), [400, 800, 1000]);
      for (final e in r) {
        expect(e.timeSec, closeTo(e.distanceM / 3.7, 1e-6));
      }
    });

    test('finds the fast block inside a slower run', () {
      final (t, d) = _track([
        ...List.filled(100, 2.0),
        ...List.filled(103, 4.0), // 412 m
        ...List.filled(100, 2.0),
      ]);
      expect(bestEfforts(t, d, targetsM: [400]).single.timeSec,
          closeTo(100, 1e-6));
    });

    test('a window edge can fall between samples at either end', () {
      // 375 m at 5 m/s takes 75 s; the other 25 m come from the 2 m/s step.
      const expected = 75 + 25 / 2;
      final slowFirst = bestEfforts(
          [0, 25, 50, 75, 100], [0, 50, 175, 300, 425],
          targetsM: [400]);
      final slowLast = bestEfforts(
          [0, 25, 50, 75, 100], [0, 125, 250, 375, 425],
          targetsM: [400]);
      expect(slowFirst.single.timeSec, closeTo(expected, 1e-6));
      expect(slowLast.single.timeSec, closeTo(expected, 1e-6));
    });

    test('a 20 m/s spike is dropped, also from windows that dilute it', () {
      final (t, d) = _track([
        ...List.filled(200, 3.5),
        ...List.filled(30, 20.0),
        ...List.filled(200, 3.5),
      ]);
      final r = bestEfforts(t, d, targetsM: [400, 1000]);
      expect(r.single.distanceM, 400);
      expect(r.single.timeSec, closeTo(400 / 3.5, 1e-6));
    });

    test('a 60 s gap is not bridged, a 20 s one is', () {
      final (t, d) = _track(List.filled(200, 3.5)); // 700 m
      final twice = [...d, for (final x in d) x + d.last];
      List<double> pausedFor(double gap) =>
          [...t, for (final x in t) x + t.last + gap];
      expect(bestEfforts(pausedFor(60), twice).map((e) => e.distanceM), [400]);
      expect(bestEfforts(pausedFor(20), twice).map((e) => e.distanceM),
          [400, 800, 1000]);
    });

    test('bad input gives nothing', () {
      expect(bestEfforts([], []), isEmpty);
      expect(bestEfforts([0, 1], [0]), isEmpty);
      expect(bestEfforts([0, 200, 190], [0, 500, 900]), isEmpty);
      expect(bestEfforts([0, 20, 40], [0, 100, 90]), isEmpty);
      expect(bestEfforts([0, double.nan], [0, 500]), isEmpty);
    });
  });

  group('criticalSpeed', () {
    // t = (d - D') / CS with CS 3.5 m/s, D' 200 m.
    final runner = [
      for (final d in [400.0, 800.0, 1000.0, 1500.0, 3000.0, 5000.0])
        _e(d, (d - 200) / 3.5),
    ];

    test('recovers a known runner within 1%', () {
      final m = criticalSpeed(runner);
      expect(m.value!.speedMps, closeTo(3.5, 0.035));
      expect(m.value!.dPrimeM, closeTo(200, 2));
      expect(m.value!.r2, closeTo(1, 1e-9));
      expect(m.value!.efforts, 6);
      expect(m.tier, Tier.estimate);
    });

    test('keeps the faster of two activities', () {
      final slower = [for (final e in runner) _e(e.distanceM, e.timeSec * 1.3)];
      for (final pool in [
        [...slower, ...runner],
        [...runner, ...slower],
      ]) {
        final v = criticalSpeed(pool).value!;
        expect(v.speedMps, closeTo(3.5, 1e-6));
        expect(v.efforts, 6);
      }
    });

    test('absent under three distinct distances', () {
      expect(criticalSpeed(const []).present, isFalse);
      expect(criticalSpeed([runner[0], runner[4], _e(3000, 900)]).present,
          isFalse);
    });

    test('absent when durations are too close', () {
      final m = criticalSpeed([_e(800, 200), _e(1000, 260), _e(1200, 320)]);
      expect(m.present, isFalse);
      expect(m.note, contains('duration'));
    });

    test('absent when the points do not fit a line', () {
      final m = criticalSpeed(
          [_e(400, 60), _e(800, 700), _e(1000, 250), _e(1500, 400)]);
      expect(m.present, isFalse);
      expect(m.note, contains('r2'));
    });

    test("absent when D' is negative", () {
      final m = criticalSpeed([_e(400, 160), _e(1000, 300), _e(3000, 780)]);
      expect(m.present, isFalse);
      expect(m.note, contains('plausible'));
    });

    test('ignores an effort no human ran', () {
      expect(criticalSpeed([...runner, _e(400, 20)]).value!.speedMps,
          closeTo(3.5, 1e-6));
    });
  });
}
