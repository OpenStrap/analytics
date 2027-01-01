// A typed night can hold an awakening longer than the 90 min the detector ever
// bridges. The stager judges heart rate against a rolling 90-min-each-way
// median, so in the middle of such an awakening the reference IS the awake
// heart rate and the time up and about was scored asleep.

import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

const int _t0 = 1700000000;

typedef _Part = ({int min, bool moving, double bpm});

/// The band off the wrist: time passes, nothing is recorded.
const double _off = -1;

/// Stages the parts back to back as one typed window.
SleepSegmentation _typedNight(List<_Part> parts) {
  final rnd = math.Random(1);
  final accel = <AccelSample>[];
  final hr = <double>[];
  var i = 0;
  for (final p in parts) {
    if (p.bpm == _off) {
      i += p.min * 60;
      continue;
    }
    for (var k = 0; k < p.min * 60; k++, i++) {
      final a = p.moving ? rnd.nextInt(9) * 0.15 : 0.0;
      accel.add(AccelSample(
          (_t0 + i) * 1000.0, math.sin(a), 0.0, math.cos(a)));
      hr.add(p.bpm + rnd.nextInt(3));
    }
  }
  return segmentSleep(accel, hr,
      forcedWindow: (onsetSec: _t0, offsetSec: _t0 + i));
}

void main() {
  for (final gap in [60, 120, 150, 240]) {
    test('$gap min up and about inside a typed night is wake', () {
      final s = _typedNight([
        (min: 360, moving: false, bpm: 54),
        (min: gap, moving: true, bpm: 78),
        (min: 90, moving: false, bpm: 54),
      ]);
      expect(s.tstSec! / 60, closeTo(450, 10));
      expect(s.wasoSec! / 60, closeTo(gap, 10));
    });
  }

  test('charging the band during the awakening does not hide it', () {
    final s = _typedNight([
      (min: 360, moving: false, bpm: 54),
      (min: 80, moving: true, bpm: 78),
      (min: 40, moving: true, bpm: _off),
      (min: 80, moving: true, bpm: 78),
      (min: 90, moving: false, bpm: 54),
    ]);
    expect(s.tstSec! / 60, closeTo(450, 10));
    expect(s.unobservedSec! / 60, closeTo(40, 2));
  });

  // Direct on the stager: streams `segmentSleep` would not build itself.
  List<StageSegment> staged(
      {bool Function(int)? hrAt,
      bool Function(int)? accelAt,
      int step = 1,
      double asleepFirst = 54,
      double awake = 78,
      bool shuffled = false}) {
    final rnd = math.Random(1);
    final grav = <GravTs>[];
    final hr = <HrTs>[];
    const from = 240 * 60, to = 390 * 60, end = 480 * 60;
    for (var i = 0; i < end; i += step) {
      final up = i >= from && i < to;
      final a = up ? rnd.nextInt(9) * 0.15 : 0.0;
      if (!up || (accelAt?.call(i) ?? true)) {
        grav.add(GravTs(_t0 + i, math.sin(a), 0, math.cos(a)));
      }
      if (!up || (hrAt?.call(i) ?? true)) {
        if (!up && asleepFirst != 54) hr.add(HrTs(_t0 + i, asleepFirst));
        hr.add(HrTs(_t0 + i, (up ? awake : 54.0) + rnd.nextInt(3)));
      }
    }
    if (shuffled) grav.shuffle(rnd);
    final s = AdvancedSleepStager.stageWindow(_t0, _t0 + end, grav, hr);
    return s.stages;
  }

  /// Minutes of the awakening staged wake.
  double wakeMin(List<StageSegment> stages) =>
      [
        for (final g in stages)
          if (g.stage == 'wake')
            math.max(0,
                math.min(g.end, _t0 + 390 * 60) - math.max(g.start, _t0 + 240 * 60))
      ].fold<num>(0, (a, b) => a + b) /
      60;

  test('the awakening is found whatever the sample order or spacing', () {
    expect(wakeMin(staged()), closeTo(150, 10));
    expect(wakeMin(staged(shuffled: true)), wakeMin(staged()));
    expect(wakeMin(staged(step: 5)), closeTo(150, 10));
  });

  test('a few heart rates in the gap are not enough to call it wake', () {
    expect(wakeMin(staged(hrAt: (i) => i % 600 == 0)), lessThan(10));
  });

  test('a gap recorded less than half the time is not called wake', () {
    expect(wakeMin(staged(accelAt: (i) => i % 10 < 4)), lessThan(60));
  });

  test('heart rates on seconds without movement data do not count', () {
    expect(
        wakeMin(staged(accelAt: (i) => i % 10 < 6, hrAt: (i) => i % 10 >= 4)),
        lessThan(60));
  });

  test('one long awakening is one disturbance', () {
    final wakes = staged().where((g) => g.stage == 'wake');
    expect(wakes, hasLength(1));
  });

  test('a repeated second counts its last heart rate only', () {
    expect(wakeMin(staged(asleepFirst: 40, awake: 55)), wakeMin(staged(awake: 55)));
  });

  test('a restless start with the heart rate still settling stays sleep', () {
    final s = _typedNight([
      (min: 120, moving: true, bpm: 66),
      (min: 360, moving: false, bpm: 54),
    ]);
    expect(s.tstSec! / 60, closeTo(480, 5));
  });

  test('hours of restless sleep at a sleeping heart rate stay sleep', () {
    final s = _typedNight([
      (min: 240, moving: false, bpm: 54),
      (min: 150, moving: true, bpm: 55),
      (min: 90, moving: false, bpm: 54),
    ]);
    expect(s.tstSec! / 60, closeTo(480, 5));
  });

  test('a window with no still stretch has no sleeping heart rate to compare',
      () {
    final s = _typedNight([(min: 300, moving: true, bpm: 60)]);
    expect(s.tstSec! / 60, closeTo(300, 5));
  });
}
