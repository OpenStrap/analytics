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

  test('a restless start with the heart rate still settling stays sleep', () {
    final s = _typedNight([
      (min: 120, moving: true, bpm: 66),
      (min: 360, moving: false, bpm: 54),
    ]);
    expect(s.tstSec! / 60, greaterThan(460));
  });

  test('hours of restless sleep at a sleeping heart rate stay sleep', () {
    final s = _typedNight([
      (min: 240, moving: false, bpm: 54),
      (min: 150, moving: true, bpm: 55),
      (min: 90, moving: false, bpm: 54),
    ]);
    expect(s.tstSec! / 60, greaterThan(460));
  });

  test('a window with no still stretch has no sleeping heart rate to compare',
      () {
    final s = _typedNight([(min: 300, moving: true, bpm: 60)]);
    expect(s.tstSec! / 60, greaterThan(280));
  });
}
