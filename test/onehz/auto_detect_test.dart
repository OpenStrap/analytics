// AutoWorkoutDetector — synthetic known-answer tests.
//
// RHR 55 / HRmax 190 throughout, so the gate is
// max(55 + 40, round(55 + 0.45·135)) = 116 bpm.
import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/workout/auto_detect.dart';
import 'package:openstrap_analytics/src/onehz/workout/sport.dart';

const _rhr = 55;
const _max = 190;

class _Hr {
  final ts = <int>[];
  final bpm = <int>[];

  /// Constant [v] for seconds [from, to).
  void flat(int from, int to, int v) {
    for (var t = from; t < to; t++) {
      ts.add(t);
      bpm.add(v);
    }
  }

  /// Linear ramp [a] → [b] over seconds [from, to).
  void ramp(int from, int to, int a, int b) {
    final n = to - from;
    for (var t = from; t < to; t++) {
      ts.add(t);
      bpm.add((a + (b - a) * (t - from) / n).round());
    }
  }
}

List<MotionPoint> _motion(int from, int to, double v,
        {int? holeFrom, int? holeTo}) =>
    [
      for (var t = from; t < to; t++)
        if (holeFrom == null || t < holeFrom || t >= holeTo!)
          MotionPoint(t, v),
    ];

List<DetectedWorkout> _detect(_Hr hr,
        {List<MotionPoint>? motion, SportClassifier? classify}) =>
    AutoWorkoutDetector.detect(
      hrTs: hr.ts,
      hrBpm: hr.bpm,
      restingBpm: _rhr,
      maxBpm: _max,
      motion: motion,
      classify: classify ?? defaultSportClassifier,
    );

/// 3 h day: rest, a gradual 20-min warm-up 70→150, 30 min at 150, rest.
/// The warm-up is slow enough that the onset bypass cannot fire.
_Hr _gradualBout() => _Hr()
  ..flat(0, 3600, 70)
  ..ramp(3600, 4800, 70, 150)
  ..flat(4800, 6600, 150)
  ..flat(6600, 10800, 70);

/// 3 h day: rest, a sharp step to 150 for 30 min, rest.
_Hr _sharpBout() => _Hr()
  ..flat(0, 3600, 70)
  ..flat(3600, 5400, 150)
  ..flat(5400, 10800, 70);

void main() {
  group('motion series with no sample inside the window', () {
    test('is judged on HR alone, like a null motion series', () {
      final hr = _gradualBout();
      final hrOnly = _detect(hr);
      expect(hrOnly, hasLength(1));

      // Motion present for the rest of the day, absent across the bout.
      final motion = _motion(0, 10800, 0.3, holeFrom: 3600, holeTo: 6600);
      final withHole = _detect(hr, motion: motion);
      expect(withHole, hasLength(1));
      expect(withHole.single.startSec, hrOnly.single.startSec);
      expect(withHole.single.endSec, hrOnly.single.endSec);
    });

    test('hands the classifier no motion features', () {
      final seen = <MotionFeatures?>[];
      final out = _detect(
        _sharpBout(),
        motion: _motion(0, 10800, 0.3, holeFrom: 3000, holeTo: 6000),
        classify: (bout, feats) {
          seen.add(feats);
          return 'x';
        },
      );
      expect(out, hasLength(1));
      expect(seen, [isNull]);
    });

    test('a measured still wrist still fails the gate without an onset', () {
      final out = _detect(_gradualBout(), motion: _motion(0, 10800, 0.01));
      expect(out, isEmpty);
    });

    test('measured motion above the gate confirms and reaches the classifier',
        () {
      final seen = <MotionFeatures?>[];
      final out = _detect(
        _gradualBout(),
        motion: _motion(0, 10800, 0.3),
        classify: (bout, feats) {
          seen.add(feats);
          return 'x';
        },
      );
      expect(out, hasLength(1));
      expect(seen.single!.meanIntensity, closeTo(0.3, 1e-9));
    });
  });

  group('onset bypass', () {
    test('a sharp HR onset survives a low-motion window', () {
      final seen = <MotionFeatures?>[];
      final out = _detect(
        _sharpBout(),
        motion: _motion(0, 10800, 0.01),
        classify: (bout, feats) {
          seen.add(feats);
          return 'x';
        },
      );
      expect(out, hasLength(1));
      expect(out.single.avgBpm, 150);
      expect(seen.single!.meanIntensity, closeTo(0.01, 1e-9));
    });

    test('abstains when there is no pre-window to measure the onset against',
        () {
      // Recording starts mid-elevation: nothing before the span.
      final hr = _Hr()
        ..flat(0, 1800, 150)
        ..flat(1800, 5400, 70);
      expect(_detect(hr), hasLength(1));
      expect(_detect(hr, motion: _motion(0, 5400, 0.01)), isEmpty);
    });
  });

  group('maxGapS', () {
    test('a hole in the record longer than maxGapS splits the span', () {
      // Two 15-min efforts with 40 min of no samples between them.
      final hr = _Hr()
        ..flat(0, 1800, 70)
        ..flat(1800, 2700, 150)
        ..flat(5100, 6000, 150)
        ..flat(6000, 9000, 70);
      final out = _detect(hr);
      expect(out, hasLength(2));
      expect(out[0].endSec, 2699);
      expect(out[1].startSec, 5100);
    });

    test('a hole no longer than maxGapS is bridged', () {
      final hr = _Hr()
        ..flat(0, 1800, 70)
        ..flat(1800, 2700, 150)
        ..flat(2760, 3600, 150)
        ..flat(3600, 6000, 70);
      final out = _detect(hr);
      expect(out, hasLength(1));
      expect(out.single.startSec, 1800);
      expect(out.single.endSec, 3599);
    });
  });

  group('merge', () {
    test('spans less than mergeGapS apart merge into one bout', () {
      // 3 min of present, resting HR between two 15-min efforts.
      final hr = _Hr()
        ..flat(0, 1800, 70)
        ..flat(1800, 2700, 150)
        ..flat(2700, 2880, 70)
        ..flat(2880, 3780, 150)
        ..flat(3780, 7000, 70);
      final out = _detect(hr);
      expect(out, hasLength(1));
      expect(out.single.startSec, 1800);
      expect(out.single.endSec, 3779);
    });

    test('spans at least mergeGapS apart stay separate', () {
      final hr = _Hr()
        ..flat(0, 1800, 70)
        ..flat(1800, 2700, 150)
        ..flat(2700, 3300, 70)
        ..flat(3300, 4200, 150)
        ..flat(4200, 7000, 70);
      expect(_detect(hr), hasLength(2));
    });
  });

  group('resting HR', () {
    test('absent resting HR abstains instead of assuming 60', () {
      final hr = _sharpBout();
      expect(
        AutoWorkoutDetector.detect(
            hrTs: hr.ts, hrBpm: hr.bpm, restingBpm: null, maxBpm: _max),
        isEmpty,
      );
      final m = autoDetectWorkouts(
          hrTs: hr.ts, hrBpm: hr.bpm, restingBpm: null, maxBpm: _max);
      expect(m.value, isNull);
      expect(m.note, 'need_input:resting_hr');
    });
  });

  group('HRmax', () {
    test('absent ceiling abstains instead of assuming 190', () {
      final hr = _sharpBout();
      expect(_detect(hr), hasLength(1));
      expect(
        AutoWorkoutDetector.detect(
            hrTs: hr.ts, hrBpm: hr.bpm, restingBpm: _rhr, maxBpm: null),
        isEmpty,
      );
      final m = autoDetectWorkouts(
          hrTs: hr.ts, hrBpm: hr.bpm, restingBpm: _rhr, maxBpm: null);
      expect(m.value, isNull);
      expect(m.note, 'need_input:hr_max');
    });

    test("the gate follows the caller's ceiling", () {
      // RHR 62, HRmax 165: gate = max(102, round(62 + 0.45·103)) = 108, so a
      // 25-min bout at 115 is a suggestion. A 190 ceiling would put the gate
      // at 120 and drop it.
      final hr = _Hr()
        ..flat(0, 3600, 70)
        ..flat(3600, 5100, 115)
        ..flat(5100, 9000, 70);
      final out = AutoWorkoutDetector.detect(
          hrTs: hr.ts, hrBpm: hr.bpm, restingBpm: 62, maxBpm: 165);
      expect(out, hasLength(1));
      expect(
        AutoWorkoutDetector.detect(
            hrTs: hr.ts, hrBpm: hr.bpm, restingBpm: 62, maxBpm: 190),
        isEmpty,
      );
    });
  });

  group('maxWorkoutMin', () {
    // 5 h day: rest, a sharp step to 150 for [minutes], rest.
    _Hr bout(int minutes) => _Hr()
      ..flat(0, 3600, 70)
      ..flat(3600, 3600 + minutes * 60, 150)
      ..flat(3600 + minutes * 60, 18000, 70);

    test('a window over the cap is dropped in HR-only mode', () {
      expect(_detect(bout(150)), isEmpty);
      // The cap itself, not the length of the day: 110 min is a suggestion.
      expect(_detect(bout(110)), hasLength(1));
    });

    test('measured motion above the gate keeps a window over the cap', () {
      final out = _detect(bout(150), motion: _motion(0, 18000, 0.3));
      expect(out, hasLength(1));
      expect(out.single.startSec, 3600);
      expect(out.single.durationMin, 149);
    });

    test('a still wrist does not lift the cap, even with a sharp onset', () {
      // The step from 70 to 150 passes the onset bypass, which lets a
      // low-motion window through the motion gate. It does not lift the cap.
      expect(_detect(bout(150), motion: _motion(0, 18000, 0.01)), isEmpty);
      expect(_detect(bout(110), motion: _motion(0, 18000, 0.01)), hasLength(1));
    });

    test('a window with no motion samples inside keeps the cap', () {
      final motion =
          _motion(0, 18000, 0.3, holeFrom: 3600, holeTo: 3600 + 150 * 60);
      expect(_detect(bout(150), motion: motion), isEmpty);
    });

    test('motion that is not a number does not lift the cap', () {
      for (final bad in [double.nan, double.infinity]) {
        final motion = _motion(0, 18000, 0.3)..[7200] = MotionPoint(7200, bad);
        expect(_detect(bout(150), motion: motion), isEmpty, reason: '$bad');
        // Under the cap nothing changes: the window is still suggested.
        expect(_detect(bout(110), motion: motion), hasLength(1),
            reason: '$bad');
      }
    });

    test('motion samples for under half the effort do not lift the cap', () {
      // High motion for the first 70 of 150 min, then no samples at all.
      final sparse = _motion(0, 18000, 0.3,
          holeFrom: 3600 + 70 * 60, holeTo: 3600 + 150 * 60);
      expect(_detect(bout(150), motion: sparse), isEmpty);
      // 80 of 150 min is over half.
      final enough = _motion(0, 18000, 0.3,
          holeFrom: 3600 + 80 * 60, holeTo: 3600 + 150 * 60);
      expect(_detect(bout(150), motion: enough), hasLength(1));
    });
  });
}
