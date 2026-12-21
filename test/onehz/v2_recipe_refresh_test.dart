// StagingMethod.v2 recipe refresh (2026-12): REM-latency guard measured in
// minutes from detected sleep onset, no direct wake→deep/REM transition,
// quiet-wrist cardiac clamp on the wake emission, deep gate 0.25.
//
// Real-night figures, measured with `dart test` on the checked-in night
// (minutes):
//   refreshed v2: wake 28.5, light 223.0, deep 120.0, REM 162.5, first REM 64.5
//   previous v2:  wake 36.5, light 200.0, deep 134.5, REM 163.0
//   cardio (default, unchanged): wake 11.0, light 303.5, deep 62.0, REM 157.5
//   Apple Watch Ultra, same night (real_night_cardio_stager_test.dart):
//                 wake 3, light 330, deep 38, REM 162
// v2 still over-calls deep against the watch on this night, so this file does
// not claim v2 is more accurate than cardio. `hypnogram_v1.csv` is today's
// default-stager output (see wallclock_agreement_test.dart), NOT ground truth:
// agreement with it only says how far v2 sits from cardio. The bounds guard the
// refresh's intent (less wake, REM kept, no REM in the first ~45 min).

import 'dart:io';
import 'package:test/test.dart';
import 'package:openstrap_analytics/onehz.dart';
import 'package:openstrap_analytics/src/onehz/sleep/advanced_stager.dart'
    show v2QuietWristForTest, v2RemLatencyGuardForTest, v2SustainedOnsetForTest;

void main() {
  group('v2 REM-latency guard', () {
    test('full at onset, fades linearly to 0 at 60 min', () {
      expect(v2RemLatencyGuardForTest(0), closeTo(3.0, 1e-12));
      expect(v2RemLatencyGuardForTest(30), closeTo(1.5, 1e-12));
      expect(v2RemLatencyGuardForTest(60), closeTo(0.0, 1e-12));
      expect(v2RemLatencyGuardForTest(240), closeTo(0.0, 1e-12));
    });
    test('pre-onset epochs are never penalised past the onset value', () {
      expect(v2RemLatencyGuardForTest(-500), closeTo(3.0, 1e-12));
    });
  });

  group('v2 sustained onset', () {
    test('first run of 10 non-wake epochs', () {
      final labels = [
        ...List.filled(3, 'awake'),
        ...List.filled(10, 'light'),
      ];
      expect(v2SustainedOnsetForTest(labels), 3);
    });
    test('a 9-epoch run broken by wake does not count', () {
      final labels = [
        ...List.filled(9, 'light'),
        'awake',
        ...List.filled(10, 'deep'),
      ];
      expect(v2SustainedOnsetForTest(labels), 10);
    });
    test('no sustained sleep gives null', () {
      expect(v2SustainedOnsetForTest(List.filled(30, 'awake')), isNull);
      expect(v2SustainedOnsetForTest(List.filled(9, 'light')), isNull);
    });
    test('a gap between epochs breaks the run', () {
      // 12 contiguous non-wake labels, but epochs 0-5 and 6-11 are an
      // hour apart, so neither side is 10 contiguous epochs.
      final labels = List.filled(12, 'light');
      final starts = [
        for (var i = 0; i < 6; i++) i * 30,
        for (var i = 0; i < 6; i++) 3600 + i * 30,
      ];
      expect(v2SustainedOnsetForTest(labels), 0);
      expect(v2SustainedOnsetForTest(labels, starts), isNull);
    });
    test('the run restarts after a gap and can still qualify', () {
      final labels = List.filled(13, 'light');
      final starts = [
        for (var i = 0; i < 3; i++) i * 30,
        for (var i = 0; i < 10; i++) 3600 + i * 30,
      ];
      expect(v2SustainedOnsetForTest(labels, starts), 3);
    });
  });

  group('v2 quiet wrist', () {
    test('still wrist with full gravity coverage is quiet', () {
      expect(
          v2QuietWristForTest(
              gravSec: 30, moveFrac: 0, jerkMax: 0, jerkScale: 1),
          isTrue);
    });
    test('missing motion data is not stillness', () {
      expect(
          v2QuietWristForTest(
              gravSec: 0, moveFrac: 0, jerkMax: 0, jerkScale: 1),
          isFalse);
      expect(
          v2QuietWristForTest(
              gravSec: 14, moveFrac: 0, jerkMax: 0, jerkScale: 1),
          isFalse);
      expect(
          v2QuietWristForTest(
              gravSec: 15, moveFrac: 0, jerkMax: 0, jerkScale: 1),
          isTrue);
    });
    test('any movement is not quiet', () {
      expect(
          v2QuietWristForTest(
              gravSec: 30, moveFrac: 0.1, jerkMax: 0, jerkScale: 1),
          isFalse);
    });
  });

  test('refreshed v2 on the real 2026-07 night', () {
    final onehzFile = File('test/onehz/fixtures/real_night_2026_07_onehz.csv');
    final rrFile = File('test/onehz/fixtures/real_night_2026_07_rr.csv');
    final hypFile =
        File('test/onehz/fixtures/real_night_2026_07_hypnogram_v1.csv');
    if (!onehzFile.existsSync() ||
        !rrFile.existsSync() ||
        !hypFile.existsSync()) {
      markTestSkipped('real night fixtures not found');
      return;
    }
    final grav = <GravTs>[];
    final hr = <HrTs>[];
    var last = 0;
    for (final l in onehzFile.readAsLinesSync().skip(1)) {
      if (l.trim().isEmpty) continue;
      final p = l.split(',');
      final t = int.parse(p[0]);
      if (t > last) last = t;
      hr.add(HrTs(t, double.parse(p[1])));
      grav.add(GravTs(
          t, double.parse(p[2]), double.parse(p[3]), double.parse(p[4])));
    }
    final rr = <RrTs>[];
    for (final l in rrFile.readAsLinesSync().skip(1)) {
      if (l.trim().isEmpty) continue;
      final p = l.split(',');
      rr.add(RrTs(int.parse(p[0]) ~/ 1000, double.parse(p[1])));
    }
    final hyp = <(int, int, String)>[];
    for (final l in hypFile.readAsLinesSync().skip(1)) {
      if (l.trim().isEmpty) continue;
      final p = l.split(',');
      hyp.add((int.parse(p[0]), int.parse(p[1]), p[2].trim()));
    }

    final session = AdvancedSleepStager.stageWindow(0, last + 1, grav, hr,
        rr: rr, method: StagingMethod.v2);

    String? at(List<(int, int, String)> segs, int t) {
      for (final (a, b, s) in segs) {
        if (t >= a && t < b) return s;
      }
      return null;
    }

    final staged = [for (final s in session.stages) (s.start, s.end, s.stage)];
    var agree = 0, labelled = 0;
    var wakeEp = 0, remEp = 0;
    int? firstRem;
    for (var t = 15; t < last + 1; t += 30) {
      final got = at(staged, t);
      if (got == 'wake') wakeEp++;
      if (got == 'rem') {
        remEp++;
        firstRem ??= t;
      }
      final cardio = at(hyp, t);
      if (cardio == null || got == null) continue;
      labelled++;
      if (cardio == got) agree++;
    }
    final agreement = agree / labelled; // with today's cardio output
    expect(agreement, greaterThan(0.5)); // measured 0.547
    expect(wakeEp / 2, lessThan(32), reason: 'previous v2: 36 min');
    expect(remEp / 2, inInclusiveRange(120, 200));
    // Onset is at the start of this window, so the guard holds REM back for
    // roughly the first 45-60 min.
    expect(firstRem, isNotNull);
    expect(firstRem!, greaterThan(45 * 60));
  });
}
