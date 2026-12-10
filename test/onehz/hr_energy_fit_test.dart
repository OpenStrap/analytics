import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

/// A straight 20 min walk or run heading north at [speedMpm], one fix every
/// 5 s, 1 Hz heart rate held at [hr].
({
  List<int> fixTs,
  List<double> lat,
  List<double> lng,
  List<double?> alt,
  List<double?> acc,
  List<int> hrTs,
  List<int> hr
}) _session(double speedMpm, int hr, {int minutes = 20, double climbPerFix = 0}) {
  const t0 = 1700000000;
  final fixTs = <int>[], hrTs = <int>[], hrs = <int>[];
  final lat = <double>[], lng = <double>[];
  final alt = <double?>[], acc = <double?>[];
  const mPerDegLat = 111195.0;
  for (var s = 0; s <= minutes * 60; s += 5) {
    fixTs.add(t0 + s);
    lat.add(48.0 + speedMpm * s / 60 / mPerDegLat);
    lng.add(2.0);
    alt.add(100 + climbPerFix * (s / 5));
    acc.add(5);
  }
  for (var s = 0; s <= minutes * 60; s++) {
    hrTs.add(t0 + s);
    hrs.add(hr);
  }
  return (
    fixTs: fixTs, lat: lat, lng: lng, alt: alt, acc: acc, hrTs: hrTs, hr: hrs);
}

List<({double x, double yPerKg})> _pairs(
    ({
      List<int> fixTs,
      List<double> lat,
      List<double> lng,
      List<double?> alt,
      List<double?> acc,
      List<int> hrTs,
      List<int> hr
    }) s,
    double rhr) =>
    HrEnergyFit.sessionPairs(
        fixTsSec: s.fixTs,
        lat: s.lat,
        lng: s.lng,
        alt: s.alt,
        accuracyM: s.acc,
        hrTsSec: s.hrTs,
        hrBpm: s.hr,
        restingHr: rhr);

void main() {
  group('ACSM reference', () {
    test('walking and running are priced, the gap between is not', () {
      expect(HrEnergyFit.netKcalPerKgMin(80), closeTo(0.04, 1e-9));
      expect(HrEnergyFit.netKcalPerKgMin(150), closeTo(0.15, 1e-9));
      expect(HrEnergyFit.netKcalPerKgMin(120), isNull); // 100-134 invalid
      expect(HrEnergyFit.netKcalPerKgMin(30), isNull);
    });
  });

  group('sessionPairs', () {
    test('a steady walk gives one pair per minute after the warm-up', () {
      final p = _pairs(_session(80, 105), 55);
      // 20 min, first 2 dropped, edge minutes may lose GPS span.
      expect(p.length, inInclusiveRange(15, 18));
      for (final q in p) {
        expect(q.x, closeTo(50, 1e-9));
        expect(q.yPerKg, closeTo(0.04, 0.002));
      }
    });

    test('a pace between walking and running yields nothing', () {
      expect(_pairs(_session(120, 120), 55), isEmpty);
    });

    test('a session that climbs is skipped whole', () {
      // 10 m of climb per 5 s fix on a flat-speed route is far over 30 m/km.
      expect(_pairs(_session(80, 105, climbPerFix: 10), 55), isEmpty);
    });

    test('heart rate at or below rest contributes nothing', () {
      expect(_pairs(_session(80, 55), 55), isEmpty);
    });
  });

  group('the fit', () {
    test('recovers the slope that generated the data', () {
      // Truth: 0.0008 kcal/kg/min per bpm. Walk at 80 m/min = 0.04 kcal/kg/min
      // needs 50 bpm above rest; a run at 160 m/min = 0.16 needs 200 above,
      // which is not physiology, so use a lower truth for the run check.
      final p = _pairs(_session(80, 105, minutes: 70), 55);
      final s = const HrEnergyFitStats().plus(p);
      final slope =
          HrEnergyFit.slopePerKg(s, restingHr: 55, hrmax: 185)!;
      expect(slope, closeTo(0.0008, 1e-5));
    });

    test('too few minutes is no fit', () {
      final s = const HrEnergyFitStats().plus(_pairs(_session(80, 105, minutes: 8), 55));
      expect(HrEnergyFit.slopePerKg(s, restingHr: 55, hrmax: 185), isNull);
    });

    test('an implausible slope is refused', () {
      // 100 bpm above rest for a 50 m/min stroll implies a VO2max near 8 ...
      final slow = const HrEnergyFitStats().plus(
          [for (var i = 0; i < 100; i++) (x: 100.0, yPerKg: 0.025)]);
      expect(HrEnergyFit.slopePerKg(slow, restingHr: 55, hrmax: 185), isNull);
      // ... and 5 bpm above rest for a 100 m/min walk implies well over 90.
      final fast = const HrEnergyFitStats().plus(
          [for (var i = 0; i < 100; i++) (x: 5.0, yPerKg: 0.05)]);
      expect(HrEnergyFit.slopePerKg(fast, restingHr: 55, hrmax: 185), isNull);
    });

    test('folds incrementally to the same answer as one batch', () {
      final a = _pairs(_session(80, 105), 55);
      final b = _pairs(_session(90, 112), 55);
      final one = const HrEnergyFitStats().plus([...a, ...b]);
      final two = const HrEnergyFitStats().plus(a).plus(b);
      expect(two.sxy, closeTo(one.sxy, 1e-9));
      expect(two.sxx, closeTo(one.sxx, 1e-9));
      final round = HrEnergyFitStats.fromJson(two.toJson());
      expect(round.minutes, two.minutes);
    });
  });

  group('the personal line in pricing', () {
    const profile =
        WorkoutUserProfile(weightKg: 72, heightCm: 178, age: 34, sex: 'male');

    test('a bout bills resting plus the slope times HR above rest', () {
      final ts = List<int>.generate(60, (i) => i);
      final rest =
          Calories.restingKcalPerS(Calories.male, 72, 178, 34) * 60;
      final k = Calories.estimateBoutCalories(
              ts, List<double>.filled(60, 105),
              profile: profile,
              hrmax: 184.2,
              restingHr: 55,
              personalSlopePerKg: 0.0008)
          .kcal;
      // 0.0008 * 72 * 50 = 2.88 kcal/min above resting for one minute.
      expect(k, closeTo(rest + 2.88, 0.01));
    });

    test('exercise minutes of a day use it, other minutes do not', () {
      final hr = List<double>.filled(60, 105);
      double active(bool ex) => Calories.dailyEnergy(hr,
              profile: profile,
              hrmax: 184.2,
              restingHr: 55,
              exerciseMinutes: List<bool>.filled(60, ex),
              personalSlopePerKg: 0.0008)!
          .active;
      expect(active(true), closeTo(2.88 * 60, 0.01));
      expect(active(false), 0.0);
    });

    test('no personal slope leaves the population line exactly as before', () {
      final hr = List<double>.filled(60, 130);
      final a = Calories.dailyEnergy(hr,
          profile: profile,
          hrmax: 184.2,
          restingHr: 55,
          exerciseMinutes: List<bool>.filled(60, true))!;
      final b = Calories.dailyEnergy(hr,
          profile: profile,
          hrmax: 184.2,
          restingHr: 55,
          exerciseMinutes: List<bool>.filled(60, true),
          personalSlopePerKg: null)!;
      expect(b.active, a.active);
      expect(math.max(a.active, 0), greaterThan(0));
    });
  });
}
