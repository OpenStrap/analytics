import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

const _t0 = 1700000000;

/// Positional ts/band arrays from (state, seconds) runs; null = no row at all.
int? _lead(List<(int?, int)> runs) {
  final ts = <int>[], band = <int>[];
  var t = _t0;
  for (final (s, n) in runs) {
    for (var i = 0; i < n; i++, t++) {
      if (s == null) continue;
      ts.add(t);
      band.add(s);
    }
  }
  return bandAwakeLeadSec(
      startSec: _t0, endSec: t, tsSec: ts, bandState: band);
}

/// 20:00 → 09:00 UTC. In bed and still from 22:00, asleep from 23:00 to 07:00.
/// The band says WAKE until 23:00, then STILL for ten minutes, then SLEEP.
///
/// [invalidAt] marks seconds from 22:00 whose accelerometer sample is invalid.
({List<AccelSample> accel, List<double> hr, List<int> band}) _reader(
    {bool Function(int sec)? invalidAt}) {
  const midnight = _t0 - (_t0 % 86400);
  final accel = <AccelSample>[], hr = <double>[], band = <int>[];
  final rnd = math.Random(7);
  for (var t = midnight - 4 * 3600; t < midnight + 9 * 3600; t++) {
    final inBed = t >= midnight - 2 * 3600 && t < midnight + 7 * 3600;
    final asleep = t >= midnight - 3600 && t < midnight + 7 * 3600;
    accel.add(AccelSample(
        t * 1000.0,
        inBed ? 0.01 * rnd.nextDouble() : 0.4 * math.cos(t / 2),
        0.0,
        inBed ? 1.0 : 1.0 + 0.3 * math.sin(t / 3),
        valid: !(invalidAt?.call(t - (midnight - 2 * 3600)) ?? false)));
    hr.add(asleep ? 55 : (inBed ? 62 : 85));
    band.add(!asleep
        ? (t > midnight ? 3 : 0)
        : (t < midnight - 3600 + 600 ? 1 : 2));
  }
  return (accel: accel, hr: hr, band: band);
}

void main() {
  const h = 3600;
  test('WAKE before sleep counts, less ten minutes for the lag', () {
    expect(_lead([(0, h), (1, 600), (2, 7 * h)]), h - 600);
    expect(_lead([(0, h), (2, 7 * h)]), h - 600);
  });

  test('STILL is not wake, and what follows it is left alone', () {
    expect(_lead([(1, h), (2, 7 * h)]), isNull);
    expect(_lead([(0, 1800), (1, 300), (0, 1800), (2, 7 * h)]), 1800 - 600);
    expect(_lead([(0, 1800), (1, 30), (0, 1770), (2, 7 * h)]), h - 600);
  });

  test('under 20 minutes of WAKE changes nothing', () {
    expect(_lead([(0, 1199), (2, 7 * h)]), isNull);
    expect(_lead([(0, 1200), (2, 7 * h)]), 600);
  });

  test('a band that never reports SLEEP was not following the night', () {
    expect(_lead([(0, 8 * h)]), isNull);
    expect(_lead([(0, 2 * h), (1, 6 * h)]), isNull);
    // A stray SLEEP is not following it either.
    expect(_lead([(0, 5 * h), (1, h), (2, 599), (1, h)]), isNull);
    expect(_lead([(0, 5 * h), (1, h), (2, 600), (1, h)]), 5 * h - 600);
  });

  test('holes: over 5 minutes, or under 95 % seen, refuse', () {
    expect(_lead([(0, 2 * h), (null, 301), (0, h), (2, 7 * h)]), isNull);
    expect(_lead([(null, 301), (0, 2 * h), (2, 7 * h)]), isNull);
    expect(
        _lead([(0, 1500), (null, 200), (0, 1500), (2, 7 * h)]), isNull);
  });

  test('the lead does not depend on how much of the night has synced', () {
    for (final slept in [600, h, 2 * h, 7 * h]) {
      expect(_lead([(0, h), (2, slept)]), h - 600);
    }
  });

  test('UP ends the stretch', () {
    expect(_lead([(0, 1800), (3, 1), (0, 1800), (2, 7 * h)]), 1800 - 600);
  });

  test('UP ends the stretch when another state shares its second', () {
    for (final pair in [(1, 3), (3, 1)]) {
      final ts = <int>[], band = <int>[];
      for (var i = 0; i < 2 * h; i++) {
        ts.add(_t0 + i);
        band.add(i == 1800 ? pair.$1 : (i < h ? 0 : 2));
        if (i == 1800) {
          ts.add(_t0 + i);
          band.add(pair.$2);
        }
      }
      expect(
          bandAwakeLeadSec(
              startSec: _t0, endSec: _t0 + 2 * h, tsSec: ts, bandState: band),
          1800 - 600,
          reason: '$pair');
    }
  });

  test('segmentSleep: the hour of reading in bed is wake, the window stays', () {
    final n = _reader();
    final base = segmentSleep(n.accel, n.hr, tzOffsetSec: 0);
    final s =
        segmentSleep(n.accel, n.hr, tzOffsetSec: 0, bandSleepState: n.band);
    expect(base.present, isTrue);
    expect(base.stages4.take(1800), isNot(everyElement('wake')),
        reason: 'the fixture must show the bug');
    final lead = s.bandAwakeLeadSec!;
    expect(lead, inInclusiveRange(40 * 60, 55 * 60));
    expect(s.stages4.take(lead), everyElement('wake'));
    expect(s.stages4.skip(lead), base.stages4.skip(lead).take(s.inBedSec! - lead));
    expect(s.window!.onsetMs, base.window!.onsetMs);
    expect(base.tstSec! - s.tstSec!, greaterThan(30 * 60));
    expect(s.toJson()['band_awake_lead_sec'], lead);
  });

  test('a second the stager abstained on stays unobserved in the lead', () {
    // 20 good seconds between two holes: too short to stage, so not wake.
    final n = _reader(
        invalidAt: (s) => (s >= 1200 && s < 1300) || (s >= 1320 && s < 1420));
    final s =
        segmentSleep(n.accel, n.hr, tzOffsetSec: 0, bandSleepState: n.band);
    final at = n.accel.indexWhere((a) => !a.valid);
    final off = (n.accel[at].tsMs - s.window!.onsetMs!) ~/ 1000;
    expect(s.bandAwakeLeadSec!, greaterThan(off + 220));
    expect(s.stages4.sublist(off, off + 220), everyElement('unobserved'));
    expect(s.stages4[off + 220], 'wake');
  });

  test('hours lying awake do not win the main night over the real sleep', () {
    // 21:00 still but awake, asleep 01:30-01:45, up until 03:25, then asleep.
    const midnight = _t0 - (_t0 % 86400);
    final accel = <AccelSample>[], hr = <double>[], band = <int>[];
    final rnd = math.Random(7);
    for (var t = midnight - 5 * h; t < midnight + 9 * h; t++) {
      final m = (t - midnight) / 60;
      final awake = m >= -180 && m < 90;
      final asleep = (m >= 90 && m < 105) || (m >= 205 && m < 415);
      final still = awake || asleep;
      accel.add(AccelSample(
          t * 1000.0,
          still ? 0.01 * rnd.nextDouble() : 0.4 * math.cos(t / 2),
          0.0,
          still ? 1.0 : 1.0 + 0.3 * math.sin(t / 3)));
      hr.add(asleep ? 52 : (awake ? 58 : 85));
      band.add(asleep ? 2 : (m >= 105 ? 3 : 0));
    }
    final base = segmentSleep(accel, hr, tzOffsetSec: 0);
    final s = segmentSleep(accel, hr, tzOffsetSec: 0, bandSleepState: band);
    expect(base.window!.onsetMs!, lessThan(midnight * 1000),
        reason: 'the fixture must show the wrong pick');
    expect(s.window!.onsetMs!, greaterThan((midnight + 3 * h) * 1000));
    expect(s.tstSec!, greaterThan(3 * h));
    expect(s.bandAwakeLeadSec, isNull);
  });

  test('a later sleep under 3 h does not win and then lose the night', () {
    // In bed 21:00-02:00, awake until midnight. Asleep again 04:00-06:30.
    const midnight = _t0 - (_t0 % 86400);
    final accel = <AccelSample>[], hr = <double>[], band = <int>[];
    final rnd = math.Random(7);
    for (var t = midnight - 5 * h; t < midnight + 9 * h; t++) {
      final m = (t - midnight) / 60;
      final awake = m >= -180 && m < 0;
      final asleep = (m >= 0 && m < 120) || (m >= 240 && m < 390);
      final still = awake || asleep;
      accel.add(AccelSample(
          t * 1000.0,
          still ? 0.01 * rnd.nextDouble() : 0.4 * math.cos(t / 2),
          0.0,
          still ? 1.0 : 1.0 + 0.3 * math.sin(t / 3)));
      hr.add(asleep ? 52 : (awake ? 58 : 85));
      band.add(asleep ? 2 : (m >= 120 ? 3 : 0));
    }
    final base = segmentSleep(accel, hr, tzOffsetSec: 0);
    final s = segmentSleep(accel, hr, tzOffsetSec: 0, bandSleepState: band);
    expect(base.present, isTrue);
    expect(s.present, isTrue);
    expect(s.window!.onsetMs, base.window!.onsetMs);
    expect(s.bandAwakeLeadSec, greaterThan(2 * h));
  });

  test('a window the user typed ignores the band', () {
    final n = _reader();
    final start = n.accel.first.tsMs ~/ 1000 + 2 * h;
    final w = (onsetSec: start, offsetSec: start + 9 * h);
    expect(
        segmentSleep(n.accel, n.hr,
                tzOffsetSec: 0, forcedWindow: w, bandSleepState: n.band)
            .bandAwakeLeadSec,
        isNull);
  });
}
