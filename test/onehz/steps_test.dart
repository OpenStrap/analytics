// MOTION — pedometry (Tier A only) + 1 Hz movement minutes.
//
// (1) TIER A live pedometer: synthetic walking at a KNOWN cadence on a 100 Hz
//     accel must recover the right step count (±1) and cadence; still/noise
//     must yield ~0; a faster cadence must read more steps than a slower one.
//     This is the ONLY path in this file that produces a step count.
// (2) CALIBRATION: a credible live bout updates the cadence model; fidgeting
//     (low confidence / out-of-band cadence) does not. The measured cadence is
//     reportable on its own and is deliberately NOT consumed by the 1 Hz path.
// (3) TIER B 1 Hz movement minutes: sedentary day → ~0; a movement block → a
//     count that scales with the block length. It emits NO steps and NO
//     cadence, and it has no HR gate and no upper ceiling — both were measured
//     against real substrate and found dead or harmful. Several tests here
//     exist specifically to keep them from coming back.
//
// Imports the motion barrel by package path (onehz.dart re-exports it too).

import 'dart:math' as math;
import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/types.dart';
import 'package:openstrap_analytics/src/onehz/motion/motion.dart';
import 'package:openstrap_analytics/src/onehz/workout/calories.dart';

/// Synthetic 100 Hz walking: arm-swing fundamental at [stepHz] with a little
/// impact harmonic, plus z-gravity. Amplitude [ampG]. Returns (x,y,z).
(List<double>, List<double>, List<double>) _walk(
  double durationS,
  double stepHz, {
  double fs = 100.0,
  double ampG = 0.25,
  double noiseG = 0.01,
}) {
  final n = (durationS * fs).round();
  final x = <double>[], y = <double>[], z = <double>[];
  // deterministic pseudo-noise (no Math.random — keep test stable)
  var seed = 12345;
  double rnd() {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    return (seed / 0x7fffffff - 0.5) * 2.0;
  }

  for (var i = 0; i < n; i++) {
    final t = i / fs;
    // Real gait's dominant accel is the VERTICAL bob (one impact per step) plus
    // arm swing; put the fundamental on z (gravity axis) so ‖a‖ actually moves.
    final s = ampG * math.sin(2 * math.pi * stepHz * t) +
        0.25 * ampG * math.sin(2 * math.pi * 2 * stepHz * t);
    x.add(0.3 * ampG * math.sin(2 * math.pi * stepHz * t) + noiseG * rnd());
    y.add(noiseG * rnd());
    z.add(1.0 + s + noiseG * rnd());
  }
  return (x, y, z);
}

void main() {
  group('Tier A — live pedometer (100 Hz)', () {
    test('120 spm (2 Hz) for 10 s → ~20 steps, cadence ≈ 120', () {
      final (x, y, z) = _walk(10.0, 2.0);
      final r = livePedometer(x, y, z, sampleRateHz: 100.0);
      expect(r.steps, inInclusiveRange(18, 22), reason: 'want ~20 steps');
      expect(r.cadenceSpm, closeTo(120.0, 15.0));
      expect(r.confidence, greaterThan(0.5));
    });

    test('slower cadence reads fewer steps than faster over equal time', () {
      final slow = _walk(20.0, 1.6); // 96 spm
      final fast = _walk(20.0, 2.2); // 132 spm
      final rs = livePedometer(slow.$1, slow.$2, slow.$3);
      final rf = livePedometer(fast.$1, fast.$2, fast.$3);
      expect(rf.steps, greaterThan(rs.steps));
    });

    test('still wrist → ~0 steps', () {
      final n = 1000;
      final x = List<double>.filled(n, 0.0);
      final y = List<double>.filled(n, 0.0);
      final z = List<double>.filled(n, 1.0);
      final r = livePedometer(x, y, z);
      expect(r.steps, lessThanOrEqualTo(1));
    });

    test('empty / tiny buffer → none', () {
      expect(livePedometer(const [], const [], const []).steps, 0);
      expect(livePedometer([1, 2], [0, 0], [1, 1]).steps, 0);
    });

    test('fidgeting (a few irregular bumps while seated) → ~0 steps', () {
      // 10 s mostly still, with 3 isolated, irregularly-spaced arm bumps.
      const fs = 100.0;
      final n = 1000;
      final x = List<double>.filled(n, 0.0);
      final y = List<double>.filled(n, 0.0);
      final z = List<double>.filled(n, 1.0);
      for (final c in [120, 470, 800]) {
        for (var k = -10; k <= 10; k++) {
          z[c + k] += 0.3 * math.cos(math.pi * k / 20); // a single lobe
        }
      }
      final r = livePedometer(x, y, z, sampleRateHz: fs);
      expect(r.steps, lessThanOrEqualTo(1),
          reason: 'isolated bumps must not form a gait run');
    });

    test('intermittent gestures never reach the min run', () {
      // alternating big/small bumps ~1.5 s apart — irregular, not gait.
      const fs = 100.0;
      final n = 1500;
      final x = List<double>.filled(n, 0.0);
      final y = List<double>.filled(n, 0.0);
      final z = List<double>.filled(n, 1.0);
      var c = 100;
      var big = true;
      while (c < n - 20) {
        final amp = big ? 0.35 : 0.12;
        for (var k = -10; k <= 10; k++) {
          z[c + k] += amp * math.cos(math.pi * k / 20);
        }
        c += big ? 90 : 220; // wildly varying spacing
        big = !big;
      }
      final r = livePedometer(x, y, z, sampleRateHz: fs);
      expect(r.steps, lessThanOrEqualTo(2));
    });
  });

  // Every expectation below is a MEASUREMENT of the shipping algorithm, not a
  // target. Synthetic gait is the easy case; the real-world numbers are the
  // OxWalk block further down.
  group('Tier A — synthetic gait is counted from the measured cadence', () {
    int stepsAt(double spm, double durationS,
        {double amp = 0.25, double fs = 100, double? tellRate}) {
      final (x, y, z) = _walk(durationS, spm / 60.0, fs: fs, ampG: amp);
      return livePedometer(x, y, z, sampleRateHz: tellRate ?? fs).steps;
    }

    test('gain is 1.00 — the default is not a population fudge factor', () {
      // Was 1.11 once and manufactured a +10.6% over-count.
      expect(StepParams.gain, 1.00);
    });

    test('raw/truth is 1.00 from 70 to 220 spm', () {
      for (final spm in const [70, 80, 100, 120, 140, 180, 220]) {
        final truth = 300 * spm / 60;
        final got = stepsAt(spm.toDouble(), 300);
        expect(got / truth, closeTo(1.00, 0.01), reason: '$spm spm');
      }
    });

    test('the documented misreads at both ends of the cadence band', () {
      // Slower than ~67 spm with ONLY a step fundamental (P >= strideS) is
      // read as a stride: 40 spm counts double. Real wrists swing the arm
      // once per stride, and on OxWalk this population was empty — but a
      // synthetic signal hits it, so it is pinned rather than hidden.
      expect(stepsAt(40, 300), 400);
      // Below that, no periodicity inside the peak band: nothing counted.
      expect(stepsAt(25, 300), 0);
      // A 300 spm sprint's step period (0.2 s) is under StepParams.stepLoS,
      // so the stride (0.4 s) is taken as the step: half the true count. A
      // documented limit — the edge never lets the strap count sprints.
      expect(stepsAt(300, 120), 300);
    });

    test('rate-agnostic: 50 Hz and 25 Hz count like 100 Hz', () {
      // The old counter's constants were in SAMPLES and it read ~8% of truth
      // at 25 Hz (OxWalk). Every constant is in seconds now.
      expect(stepsAt(110, 300, fs: 50) / 550, closeTo(1.0, 0.01));
      expect(stepsAt(110, 300, fs: 25) / 550, closeTo(1.0, 0.02));
    });

    test('a mislabelled rate barely moves the count inside the band', () {
      // Duration and step period both scale with the assumed rate, so their
      // ratio — the count — does not. Only the 60-240 spm band edges shift.
      expect(
          stepsAt(110, 300, fs: 50, tellRate: 100) / 550, closeTo(1.0, 0.02));
    });

    test('per-minute chunking costs at most a few steps per boundary', () {
      // still -> N steps at 110 spm -> still, counted in 60 s chunks the way
      // calcSteps and the edge's live path do.
      int chunked(int n) {
        final walkS = n / (110 / 60.0);
        final (wx, wy, wz) = _walk(walkS, 110 / 60.0);
        final sig = <double>[
          ...List<double>.filled(300, 1.0),
          for (var i = 0; i < wx.length; i++)
            math.sqrt(wx[i] * wx[i] + wy[i] * wy[i] + wz[i] * wz[i]),
          ...List<double>.filled(300, 1.0),
        ];
        final minutes = <List<double>>[
          for (var i = 0; i < sig.length; i += 6000)
            sig.sublist(i, math.min(i + 6000, sig.length))
        ];
        return calcSteps(minutes);
      }

      expect(chunked(1000) / 1000, closeTo(1.0, 0.02));
      expect(chunked(10000) / 10000, closeTo(1.0, 0.02));
    });

    test('a walk shorter than the minimum run is not credited', () {
      // StepParams.minRun seconds of periodic signal is what makes it gait.
      expect(stepsAt(120, 5), 0);
      expect(stepsAt(120, 20), inInclusiveRange(36, 42));
    });

    test('the minimum run is measured in seconds, not segments', () {
      // 7.5 s is eight segments, the last one half a second long.
      expect(stepsAt(120, 7.5), 0);
    });

    test('a non-finite sample rate counts nothing instead of throwing', () {
      final (x, y, z) = _walk(20, 2.0);
      expect(livePedometer(x, y, z, sampleRateHz: double.infinity).steps, 0);
      expect(livePedometer(x, y, z, sampleRateHz: double.nan).steps, 0);
    });

    test('one weak footfall does not reset the run', () {
      // The old counter dropped its whole confirm run on one sub-threshold
      // pair — the main reason it under-counted real walking.
      final (x, y, z) = _walk(60, 2.0);
      for (var i = 3000; i < 3050; i++) {
        z[i] = 1.0; // ~half a step flattened
      }
      expect(livePedometer(x, y, z).steps, inInclusiveRange(114, 122));
    });
  });

  // ── OxWalk: real free-living wrist ground truth ───────────────────────────
  //
  // Measured 2026-10-23 with `dart run tool/oxwalk_validate.dart` against
  // OxWalk (Small, von Fritsch, Doherty, Khalid, Price; Oxford, Dec 2022,
  // CC BY) — 39 adults, unscripted free living, dominant wrist + hip, camera
  // ground truth. Chunked exactly as production does (60 s), raw, gain 1.00.
  //
  //                  previous peak counter     this counter
  //   Wrist 100 Hz   MAPE 33.0%  5/39 ±10%     MAPE 16.7%  21/39 ±10%
  //                  walkers bias -25.4%       walkers bias -10.4%
  //                  totals -19.8%             totals -7.3%
  //   Wrist  50 Hz   MAPE 33.6%                MAPE 16.9%   (/2 decimated)
  //   Wrist  25 Hz   MAPE 91.9%  <- dead       MAPE 17.3%
  //   Hip   100 Hz   MAPE 29.5%                MAPE 17.6%
  //   worst over-count: P28 (rhythmic arm work) 258 true -> 696 counted
  //   chunking cost: -2.4% vs one contiguous buffer
  //
  // The gate thresholds (ampG, regHi, regLo, minRun) were chosen by grid
  // search with leave-one-participant-out validation: the held-out MAPE was
  // 17.5%, and 38 of 39 folds picked this same configuration.
  //
  // The dataset is 290 MB and deliberately not committed, so nothing here
  // re-measures it. What this pins is the CONFIGURATION those numbers describe.
  group('Tier A — OxWalk-measured configuration (2026-10-23)', () {
    test('the parameters OxWalk was measured against have not moved', () {
      const why = 'The OxWalk numbers above were measured against this exact '
          'configuration. If you changed it deliberately, re-run '
          'tool/oxwalk_validate.dart on the 39 participants and update the '
          'numbers here and in StepParams.';
      expect(StepParams.gain, 1.00, reason: why);
      expect(StepParams.winS, 4.0, reason: why);
      expect(StepParams.hopS, 1.0, reason: why);
      expect(StepParams.decimateAboveHz, 50, reason: why);
      expect(StepParams.lagLoS, 0.2, reason: why);
      expect(StepParams.lagHiS, 2.0, reason: why);
      expect(StepParams.peakLoS, 0.25, reason: why);
      expect(StepParams.peakHiS, 1.6, reason: why);
      expect(StepParams.harmonic, 0.8, reason: why);
      expect(StepParams.strideS, 0.9, reason: why);
      expect(StepParams.halfAc, -0.4, reason: why);
      expect(StepParams.stepLoS, 0.25, reason: why);
      expect(StepParams.stepHiS, 1.0, reason: why);
      expect(StepParams.ampG, 0.04, reason: why);
      expect(StepParams.regHi, 0.6, reason: why);
      expect(StepParams.regLo, 0.2, reason: why);
      expect(StepParams.minRun, 8, reason: why);
    });

    test('gain stays 1.00 — a population multiplier is not a calibration', () {
      // OxWalk's best single gain is 1.03 (MAPE 16.7% -> 15.7%), inside the
      // noise of 39 participants, and the residual error is not
      // multiplicative: the 45-81 age band is near zero bias while the others
      // under-count ~7%.
      expect(StepParams.gain, 1.00);
    });
  });

  group('Calibration', () {
    test('credible walking bout seeds + refines the model', () {
      const live = PedometerResult(220, 120, 110.0, 0.25, 0.8);
      final c1 = calibrateCadence(null, live, 0.06);
      expect(c1, isNotNull);
      expect(c1!.cadenceSpm, closeTo(110.0, 0.01));
      expect(c1.n, 1);
      const live2 = PedometerResult(200, 120, 100.0, 0.8, 0.7);
      final c2 = calibrateCadence(c1, live2, 0.05);
      expect(c2!.cadenceSpm, closeTo(105.0, 0.01)); // running mean of 110,100
      expect(c2.n, 2);
    });

    test('fidgeting (low confidence / out-of-band cadence) is ignored', () {
      final prior = const StepCalibration(cadenceSpm: 110, refEnmo: 0.06, n: 5);
      // low confidence
      expect(
          calibrateCadence(
              prior, const PedometerResult(10, 30, 110, 0.2, 0.2), 0.06),
          same(prior));
      // implausible cadence (200 spm)
      expect(
          calibrateCadence(
              prior, const PedometerResult(100, 30, 200, 0.2, 0.9), 0.06),
          same(prior));
      // too short
      expect(
          calibrateCadence(
              prior, const PedometerResult(20, 10, 110, 0.2, 0.9), 0.06),
          same(prior));
    });

    test('round-trips through JSON', () {
      const c = StepCalibration(cadenceSpm: 112.5, refEnmo: 0.071, n: 9);
      final back = StepCalibration.fromJson(c.toJson());
      expect(back!.cadenceSpm, closeTo(112.5, 1e-6));
      expect(back.refEnmo, closeTo(0.071, 1e-6));
      expect(back.n, 9);
    });
  });

  group('Tier B — personalDynFloor', () {
    test('insufficient pooled history → null (never a constant)', () {
      expect(personalDynFloor(List<double>.filled(1999, 0.5)), isNull);
      expect(personalDynFloor(List<double>.filled(2000, 0.5)), isNotNull);
      expect(personalDynFloor(const []), isNull);
    });

    test('a degenerate (all-zero) pool → null, not a floor of 0', () {
      // A floor of 0 would pass every minute — abstaining is the honest answer.
      expect(personalDynFloor(List<double>.filled(3000, 0.0)), isNull);
    });

    test('returns the requested quantile of the pooled distribution', () {
      final pool = [for (var i = 0; i < 3000; i++) i / 3000.0];
      expect(personalDynFloor(pool), closeTo(0.9, 0.01));
      expect(personalDynFloor(pool, quantile: 0.5), closeTo(0.5, 0.01));
    });

    test('the minimum-history requirement is a named, overridable constant',
        () {
      expect(personalDynFloorMinMinutes, 2000);
      expect(personalDynFloor(List<double>.filled(50, 0.4), minMinutes: 10),
          closeTo(0.4, 1e-9));
    });
  });

  // The storage-bound variant. A caller that prunes its raw substrate within
  // days cannot re-read trailing minutes, so it persists ONE value per day.
  group('Tier B — personalDynFloorFromDailySummaries', () {
    test('too few trailing days → null (never a constant)', () {
      expect(
          personalDynFloorFromDailySummaries(
              List<double>.filled(personalDynFloorMinDays - 1, 0.44)),
          isNull);
      expect(
          personalDynFloorFromDailySummaries(
              List<double>.filled(personalDynFloorMinDays, 0.44)),
          isNotNull);
      expect(personalDynFloorFromDailySummaries(const []), isNull);
    });

    test('a single anomalous day cannot move the floor (median, not mean)', () {
      // The whole point of a multi-day anchor: one day spent travelling, or
      // with the wrist in an odd posture, must not drag the threshold.
      final normal = <double>[0.44, 0.43, 0.45, 0.44, 0.46, 0.43, 0.45];
      final withOutlier = [...normal, 9.0];
      final a = personalDynFloorFromDailySummaries(normal)!;
      final b = personalDynFloorFromDailySummaries(withOutlier)!;
      expect((a - b).abs(), lessThan(0.02),
          reason: 'a 20x outlier day must barely move a median-based floor');
    });

    test('degenerate/non-positive day summaries are dropped, not averaged in',
        () {
      expect(personalDynFloorFromDailySummaries(List<double>.filled(8, 0.0)),
          isNull);
      final mixed = <double>[0.44, 0.0, 0.45, -1.0, 0.43, 0.44, 0.46, 0.45];
      // Only the 6 positive days survive, which still clears the minimum.
      expect(personalDynFloorFromDailySummaries(mixed), closeTo(0.445, 0.01));
    });
  });

  group('Tier B — dailyDynSummary (what the caller persists)', () {
    List<MotionMinute> mins(List<double> dyn, {int n = 60}) => [
          for (var i = 0; i < dyn.length; i++)
            MotionMinute(i * 60000.0, n, 0.055, 0.02, 1.055, dyn[i]),
        ];

    test('a day too thin to summarise yields null, not a fabricated level', () {
      expect(dailyDynSummary(mins(List<double>.filled(59, 0.4))), isNull);
      expect(dailyDynSummary(mins(List<double>.filled(60, 0.4))), isNotNull);
      expect(dailyDynSummary(const []), isNull);
    });

    test('uncovered minutes do not count toward the summary', () {
      // 200 rows but all sparse → below the covered-minute floor → null.
      expect(
          dailyDynSummary(mins(List<double>.filled(200, 0.4), n: 5)), isNull);
    });

    test('summarises this day at the same quantile the floor is defined on',
        () {
      final day = [for (var i = 0; i < 1000; i++) i / 1000.0];
      expect(dailyDynSummary(mins(day)), closeTo(0.9, 0.01));
    });

    test('round-trips: per-day summaries feed the multi-day floor', () {
      // End-to-end of the persistence path: summarise each day, pool the
      // summaries, get a floor — the exact sequence the caller performs.
      final summaries = <double>[
        for (var d = 0; d < 7; d++)
          dailyDynSummary(mins([for (var i = 0; i < 500; i++) i / 1000.0]))!
      ];
      final floor = personalDynFloorFromDailySummaries(summaries);
      expect(floor, isNotNull);
      expect(floor!, greaterThan(0));
    });
  });

  group('Tier B — 1 Hz active-minutes estimate', () {
    // Per-minute motion rows built directly (bypassing enmoSeries). ENMO/MAD/
    // meanMag are filled with DELIBERATELY MISLEADING values: every sedentary
    // minute carries an ENMO of 0.055 g, just above the absolute 0.05 g walking
    // floor the old estimator used. If anything ever re-introduces an ENMO-based
    // decision path, these tests break loudly instead of shipping 39k steps.
    List<MotionMinute> rows(List<double> dyn) => [
          for (var i = 0; i < dyn.length; i++)
            MotionMinute(i * 60000.0, 60, 0.055, 0.02, 1.055, dyn[i]),
        ];
    const sedDyn = 0.02; // a sedentary minute's dynamic amplitude (g)
    const walkDyn = 0.60; // an ambulatory minute's (g)
    const floorG =
        0.375; // the kind of value personalDynFloor yields in practice
    // A day = `sed` sedentary minutes then `walk` ambulatory minutes.
    List<MotionMinute> day(int sed, int walk) => rows([
          ...List<double>.filled(sed, sedDyn),
          ...List<double>.filled(walk, walkDyn),
        ]);
    // A measured personal cadence from Tier A (100 Hz, real counts).
    const cal = StepCalibration(cadenceSpm: 110, refEnmo: 0.06, n: 10);

    test('COLD START: no personal floor → ABSTAIN with a need_baseline note',
        () {
      final m = dailyActiveMinutes(day(120, 30),
          personalDynFloorG: null, historyDaysAvailable: 3);
      expect(m.present, isFalse, reason: 'no constant fallback is permitted');
      expect(m.confidence, 0);
      expect(m.tier, Tier.estimate);
      // DAYS, not minutes: the only floor builder a storage-bound caller can
      // use (personalDynFloorFromDailySummaries) is gated on days, and edge
      // passes a day count. This used to read have=3,need=2000. The need is
      // the FROZEN-floor gate, since that is what keeps the floor null.
      expect(m.note, 'need_baseline:have=3,need=$enrollmentDaysForFrozenFloor');
    });

    test('cold-start note never reads as met while the floor is still null',
        () {
      // Days 5-13 have enough history for the summary median but not for the
      // frozen floor, so the caller still passes null. The note used to say
      // have=9,need=5, which reads as an unlocked gate on an absent metric.
      for (final have in [5, 9, enrollmentDaysForFrozenFloor - 1]) {
        final m = dailyActiveMinutes(day(120, 30),
            personalDynFloorG: null, historyDaysAvailable: have);
        expect(m.present, isFalse);
        expect(m.note,
            'need_baseline:have=$have,need=$enrollmentDaysForFrozenFloor');
      }
      // A caller that unlocks on the bare summary median says so.
      final early = dailyActiveMinutes(day(120, 30),
          personalDynFloorG: null,
          historyDaysAvailable: 3,
          requiredHistoryDays: personalDynFloorMinDays);
      expect(early.note, 'need_baseline:have=3,need=$personalDynFloorMinDays');
    });

    test(
        'REGRESSION: an unusable floor past the history gate is not a met '
        'need_baseline note', () {
      for (final floor in [double.nan, 0.0, null]) {
        final m = dailyActiveMinutes(day(120, 30),
            personalDynFloorG: floor,
            historyDaysAvailable: enrollmentDaysForFrozenFloor + 6);
        expect(m.present, isFalse);
        expect(m.note, isNot(startsWith('need_baseline')), reason: '$floor');
      }
    });

    test('an off-wrist HOUR between moving minutes does not make one bout', () {
      // an-motion-2. Four isolated moving minutes an hour apart. enmoSeries
      // emits NO MotionMinute for a fully-absent minute, so the old test
      // `idx[end+1] == idx[end] + 1` was adjacency in the gap-COMPACTED list
      // and these four sat "consecutive". PRE-FIX: activeMinutes 4, bouts 1.
      final scattered = [
        for (final min in [0, 60, 120, 180])
          MotionMinute(min * 60000.0, 60, 0.055, 0.02, 1.055, walkDyn),
      ];
      final m = dailyActiveMinutes(scattered,
          personalDynFloorG: floorG, minBoutMin: 3);
      expect(m.value!.activeMinutes, 0);
      expect(m.value!.boutCount, 0);
    });

    test('a run broken by ONE absent minute is two sub-bout stretches', () {
      // Same root cause, minimum case: minutes 0,1 then 3,4 (minute 2 absent).
      // Adjacent in the list, an hour apart or one minute apart it makes no
      // difference — the clock says they are not one run of 4.
      final split = [
        for (final min in [0, 1, 3, 4])
          MotionMinute(min * 60000.0, 60, 0.055, 0.02, 1.055, walkDyn),
      ];
      final m =
          dailyActiveMinutes(split, personalDynFloorG: floorG, minBoutMin: 3);
      expect(m.value!.activeMinutes, 0, reason: 'neither stretch reaches 3');
      expect(m.value!.boutCount, 0);
    });

    test('a partially-worn day reports coverage against the DAY, not the span',
        () {
      // an-motion-5. 4 h worn out of 24. enmoSeries(expectedMinutes: 1440)
      // reports 0.167 for this substrate; dailyActiveMinutes reported 1.000
      // (and confidence 0.30, its ceiling) because it divided by the WORN span.
      final worn = day(210, 30); // 240 contiguous covered minutes
      final honest = dailyActiveMinutes(worn,
          personalDynFloorG: floorG, expectedMinutes: 1440);
      expect(honest.value!.coverage, closeTo(240 / 1440, 1e-9)); // 0.1667
      expect(honest.confidence, closeTo(0.1, 1e-9),
          reason: 'confidence keys off coverage; 0.30 was the pre-fix value');
      // Without expectedMinutes the span denominator still applies — that is a
      // different, documented claim, not the fraction of a day.
      final spanOnly = dailyActiveMinutes(worn, personalDynFloorG: floorG);
      expect(spanOnly.value!.coverage, 1.0);
    });

    test('a non-positive floor is treated as absent, not as "pass everything"',
        () {
      final m = dailyActiveMinutes(day(120, 30), personalDynFloorG: 0.0);
      expect(m.present, isFalse);
      expect(m.note, startsWith('need_baseline:'));
    });

    test(
        'REGRESSION: a day whose sedentary minutes sit just above an ABSOLUTE '
        '0.05 g floor produces no active minutes', () {
      // The measured failure shape: a calibration excursion lifted every
      // sedentary minute of one day above the old absolute 0.05 g gate, and the
      // day reported 39,384 steps against a true ~2,000. The personal floor is
      // a multi-day reference, so a whole quiet day sitting at 0.055 g simply
      // sits far below it — there is nothing for a drift to push it over.
      final drifted = rows(List<double>.filled(1400, 0.055));
      final m = dailyActiveMinutes(drifted, personalDynFloorG: floorG);
      expect(m.value!.activeMinutes, 0);
      expect(m.value!.boutCount, 0);
    });

    test('REGRESSION: a quiet day cannot collapse its own threshold', () {
      // The mirror-image failure of a SAME-DAY relative baseline (day p20 +
      // 4·MAD): on a quiet day the baseline collapses and everything passes.
      // The floor here comes from history, so a quiet day stays quiet.
      final quiet = rows(List<double>.filled(1400, sedDyn));
      final m = dailyActiveMinutes(quiet, personalDynFloorG: floorG);
      expect(m.value!.activeMinutes, 0);
    });

    test('a movement block over a sedentary day → that many active minutes',
        () {
      final m = dailyActiveMinutes(day(120, 30), personalDynFloorG: floorG);
      expect(m.present, isTrue);
      expect(m.value!.activeMinutes, 30);
      expect(m.value!.boutCount, 1);
      expect(m.value!.dynFloorG, closeTo(floorG, 1e-12));
      expect(m.tier, Tier.estimate);
    });

    test('CONTRACT: no step count or cadence is ever emitted', () {
      // The whole point of the rewrite. 1 Hz cannot identify gait (aliasing)
      // and wrist amplitude ranks arm work ABOVE walking, so any minutes ->
      // steps conversion is fabrication. Guard the serialised surface too, so
      // a future change cannot quietly reintroduce a step field.
      final m = dailyActiveMinutes(day(120, 30), personalDynFloorG: floorG);
      final json = m.value!.toJson();
      for (final banned in const [
        'steps',
        'steps_low',
        'steps_high',
        'cadence_low_spm',
        'cadence_high_spm',
        'cadence_source',
      ]) {
        expect(json.containsKey(banned), isFalse,
            reason: '$banned must not be emitted by the 1 Hz path');
      }
      expect(m.note, contains('NOT walking'));
    });

    test('more movement → more active minutes', () {
      final few = dailyActiveMinutes(day(120, 10), personalDynFloorG: floorG);
      final many = dailyActiveMinutes(day(120, 40), personalDynFloorG: floorG);
      expect(many.value!.activeMinutes, greaterThan(few.value!.activeMinutes));
    });

    test('NO CEILING: the highest-amplitude minutes still COUNT', () {
      // A `floor x 3` ceiling used to reject these as "vigorous non-gait".
      // It was measured against 4 days of real substrate and rejected ZERO
      // minutes, with 0.42-0.55 g of headroom to each day's maximum — so the
      // only thing it could ever exclude was a genuinely hard session. A
      // volume metric that discards its highest-volume minutes is broken.
      final m = dailyActiveMinutes(
          rows([
            ...List<double>.filled(120, sedDyn),
            ...List<double>.filled(30, floorG * 5),
          ]),
          personalDynFloorG: floorG);
      expect(m.value!.activeMinutes, 30,
          reason: 'hard exertion is the MOST movement, not none');
    });

    test('NO HR GATE: movement at resting HR still counts', () {
      // A `restingHr + 8 bpm` gate used to sit here. Measured across 4 real
      // days it changed the answer by exactly ZERO minutes, while sitting at
      // ~6% of heart-rate reserve (below every ACSM band) and failing in the
      // wrong direction — a PPG dropout deleted minutes the accelerometer had
      // measured fine. The API no longer accepts HR at all, which is the
      // structural guarantee that it cannot come back by accident.
      final m = dailyActiveMinutes(day(120, 30), personalDynFloorG: floorG);
      expect(m.value!.activeMinutes, 30);
      expect(m.inputs_used, isNot(contains('hr_per_min')),
          reason: 'the metric must not claim an HR input it never reads');
    });

    test('BOUT GATE: an isolated elevated minute does not count on its own',
        () {
      final d = List<double>.filled(60, sedDyn);
      d[30] = walkDyn;
      final m = dailyActiveMinutes(rows(d), personalDynFloorG: floorG);
      expect(m.value!.activeMinutes, 0);
      expect(m.value!.boutCount, 0);
    });

    test('BOUT GATE: exactly at the boundary — 3 in a row counts, 2 does not',
        () {
      final d2 = List<double>.filled(60, sedDyn);
      d2[30] = walkDyn;
      d2[31] = walkDyn;
      expect(
          dailyActiveMinutes(rows(d2), personalDynFloorG: floorG)
              .value!
              .activeMinutes,
          0);

      final d3 = List<double>.filled(60, sedDyn);
      d3[30] = walkDyn;
      d3[31] = walkDyn;
      d3[32] = walkDyn;
      expect(
          dailyActiveMinutes(rows(d3), personalDynFloorG: floorG)
              .value!
              .activeMinutes,
          3);
    });

    test(
        'BOUT GATE: a coverage gap breaks the run rather than stitching two '
        'short bouts together', () {
      // 4 elevated minutes total but never 3 adjacent, so none of it counts.
      final d = List<double>.filled(60, sedDyn);
      d[10] = walkDyn;
      d[11] = walkDyn;
      d[20] = walkDyn;
      d[21] = walkDyn;
      final m = dailyActiveMinutes(rows(d), personalDynFloorG: floorG);
      expect(m.value!.activeMinutes, 0);
    });

    test('a measured Tier A cadence is NOT consumed by the 1 Hz path', () {
      // `calibrateCadence` still measures a real walking cadence from the
      // 100 Hz path and that number is reportable on its own. What it must
      // never do again is multiply 1 Hz movement minutes into a step count:
      // the minutes are not specifically ambulation, so scaling them by a
      // walking cadence produces a number about nothing. The API enforces
      // this structurally — there is no `calib` parameter to pass.
      expect(cal.cadenceSpm, greaterThan(0),
          reason: 'the calibration type itself is retained for Tier A');
      final m = dailyActiveMinutes(day(120, 30), personalDynFloorG: floorG);
      expect(m.value!.toJson().keys, isNot(contains('cadence_source')));
    });

    test('empty motion → absent ESTIMATE', () {
      final m = dailyActiveMinutes(const [], personalDynFloorG: floorG);
      expect(m.present, isFalse);
      expect(m.tier, Tier.estimate);
      expect(m.note, 'no motion minutes');
    });

    test('too few covered minutes → absent, not a fabricated zero', () {
      final sparse = [
        for (var i = 0; i < 3; i++)
          MotionMinute(i * 60000.0, 60, 0.055, 0.02, 1.055, walkDyn),
      ];
      final m = dailyActiveMinutes(sparse, personalDynFloorG: floorG);
      expect(m.present, isFalse);
      // uncovered minutes are excluded before the count, too
      final uncovered = [
        for (var i = 0; i < 100; i++)
          MotionMinute(i * 60000.0, 5, 0.055, 0.02, 1.055, walkDyn),
      ];
      expect(dailyActiveMinutes(uncovered, personalDynFloorG: floorG).present,
          isFalse);
    });

    test('toJson carries active minutes and the floor, and nothing about steps',
        () {
      final j = dailyActiveMinutes(day(120, 30), personalDynFloorG: floorG)
          .value!
          .toJson();
      expect(j['active_min'], 30);
      expect(j['bout_count'], 1);
      expect(j['dyn_floor_g'], closeTo(floorG, 1e-9));
      expect(j.keys.where((k) => k.contains('step')), isEmpty);
      expect(j.keys.where((k) => k.contains('cadence')), isEmpty);
    });
  });

  group('Tier B — PROPERTY: calibration invariance end to end', () {
    // Build a synthetic 1 Hz day, run the whole pipeline (enmoSeries →
    // personalDynFloor → dailyStepEstimate), then run it again through a
    // corrupted sensor — a constant per-axis OFFSET plus a per-axis GAIN — and
    // require the same number of active minutes. This is the exact fault that
    // produced 39,384 steps on a real day, so it is the regression that matters
    // most: the answer must not depend on the sensor's calibration state.
    List<AccelSample> synth(
      int minutes, {
      required double Function(int) amp,
      double gx = 1.0,
      double gy = 1.0,
      double gz = 1.0,
      double bx = 0.0,
      double by = 0.0,
      double bz = 0.0,
    }) {
      final out = <AccelSample>[];
      for (var m = 0; m < minutes; m++) {
        final a = amp(m);
        // Motion DIRECTION rotates between axes so per-axis gains cannot cancel
        // by a trivial common factor — the invariance being tested is real.
        final axis = m % 3;
        for (var s = 0; s < 60; s++) {
          final i = m * 60 + s;
          final p = i.isEven ? a : -a;
          final x = (axis == 0 ? p : 0.0);
          final y = (axis == 1 ? p : 0.0) - 0.05;
          final z = (axis == 2 ? p : 0.0) + 1.03;
          out.add(
              AccelSample(i * 1000.0, gx * x + bx, gy * y + by, gz * z + bz));
        }
      }
      return out;
    }

    // History pool: a CONTINUOUS, low-skewed spread of minute intensities, the
    // shape a real 24/7 wrist stream has — most minutes near-still, a long
    // right tail. Its p90 is what personalDynFloor will pick up.
    double poolAmp(int m) {
      final u = (m % 200) / 200.0;
      return 0.01 + 0.5 * u * u;
    }

    // The day under test: near-still, except one 30-minute walk.
    double dayAmp(int m) =>
        (m >= 600 && m < 630) ? 0.60 : 0.01 + 0.0004 * (m % 40);

    ({int active, double floor}) run({
      double gx = 1.0,
      double gy = 1.0,
      double gz = 1.0,
      double bx = 0.0,
      double by = 0.0,
      double bz = 0.0,
    }) {
      final pool = enmoSeries(synth(2400,
          amp: poolAmp, gx: gx, gy: gy, gz: gz, bx: bx, by: by, bz: bz));
      final today = enmoSeries(synth(720,
          amp: dayAmp, gx: gx, gy: gy, gz: gz, bx: bx, by: by, bz: bz));
      final floor = personalDynFloor([for (final m in pool.minutes) m.dynAmp]);
      expect(floor, isNotNull, reason: '2400 pooled minutes is enough history');
      final est = dailyActiveMinutes(today.minutes, personalDynFloorG: floor);
      expect(est.present, isTrue);
      return (active: est.value!.activeMinutes, floor: floor!);
    }

    test('the clean sensor finds the walk', () {
      final r = run();
      expect(r.active, 30, reason: 'the one 30-minute walk, and only it');
    });

    test('a constant per-axis OFFSET changes nothing', () {
      expect(run(bx: 0.05, by: -0.04, bz: 0.06).active, run().active);
    });

    test('a per-axis GAIN error changes nothing', () {
      expect(run(gx: 1.05, gy: 0.96, gz: 1.03).active, run().active);
    });

    test('OFFSET + GAIN together change nothing', () {
      final clean = run();
      final corrupt =
          run(gx: 1.05, gy: 0.96, gz: 1.03, bx: 0.05, by: -0.04, bz: 0.06);
      expect(corrupt.active, clean.active);
      // The floor itself DOES move — it rides the same gain the feature does,
      // which is precisely why the decision does not move.
      expect(corrupt.floor, isNot(closeTo(clean.floor, 1e-12)));
    });
  });

  group('Calories — BMR + daily TDEE', () {
    test('Mifflin–St Jeor matches the textbook (M, 80kg, 180cm, 30y)', () {
      // 10*80 + 6.25*180 - 5*30 + 5 = 800 + 1125 - 150 + 5 = 1780
      expect(Calories.mifflinBmrKcalDay(80, 180, 30, 'male'),
          closeTo(1780.0, 1e-6));
      // women: ... - 161 = 1614
      expect(Calories.mifflinBmrKcalDay(80, 180, 30, 'female'),
          closeTo(1614.0, 1e-6));
    });

    test('all-resting day → total ≈ basal, active ≈ 0', () {
      final profile = const WorkoutUserProfile(
          weightKg: 80, heightCm: 180, age: 30, sex: 'male');
      // 1440 minutes at a low HR (40% HRmax → below active surplus)
      final hr = List<double>.filled(1440, 70.0);
      final e = Calories.dailyEnergy(hr,
          profile: profile, hrmax: 190, restingHr: 60)!;
      expect(e.basal, closeTo(1780.0, 1.0));
      expect(e.active, closeTo(0.0, 60.0)); // tiny if any
      expect(e.total, greaterThanOrEqualTo(e.basal));
    });

    test('the flex gate moves with the CALLER-SUPPLIED ceiling, not 220−age',
        () {
      // TS-03a: there is no `220 − age` fallback left in here — `hrmax` is
      // required, and it is what sets the flex gate. Two ceilings for the same
      // 30 y/o (220−30 = 190 vs Tanaka 208−0.7·30 = 187) put the gate at 112.0
      // vs 110.8 bpm at RHR 60, so a day spent at 111 bpm is entirely basal on
      // one and entirely active on the other. That divergence is the bug the
      // single dispatched definition exists to remove; this pins that the
      // number in front of it is what decides.
      final profile = const WorkoutUserProfile(
          weightKg: 80, heightCm: 180, age: 30, sex: 'male');
      final hr = List<double>.filled(480, 111.0); // 8 h: a 24 h day at 111 is refused (#111)
      final wide = Calories.dailyEnergy(hr,
          profile: profile, hrmax: 190, restingHr: 60)!;
      final tanaka = Calories.dailyEnergy(hr,
          profile: profile, hrmax: 187, restingHr: 60)!;
      expect(wide.active, 0.0);
      expect(tanaka.active, greaterThan(0.0));
    });

    test('MOT-02: a 100 bpm day is not "active"', () {
      // The gate sits at the ACSM moderate floor, well above the region where
      // Keytel is extrapolating off the end of its own fitted exercise data.
      // MEASURED on whoop-4.db (9 days, 70 kg/170 cm/30 y male stand-in, Tanaka
      // 187) when the gate first moved: billed wake minutes 39.4 % → 4.9 %,
      // daily ACTIVE energy min/median/max 769/1955/4062 → 9/48/1917 kcal.
      // Everyone's active energy drops; the quiet days lose nearly all of it,
      // which is the point.
      final profile = const WorkoutUserProfile(
          weightKg: 70, heightCm: 170, age: 30, sex: 'male');
      // 16 h of ordinary waking at 100 bpm — under the gate (60 + 0.4·127 =
      // 110.8), so none of it is billed as exercise.
      final quiet = List<double>.filled(960, 100.0);
      expect(
          Calories.dailyEnergy(quiet,
                  profile: profile, hrmax: 187, restingHr: 60)!
              .active,
          0.0);
      // A real session still bills: 45 min at 145 bpm.
      final session = <double>[
        ...List<double>.filled(915, 100.0),
        ...List<double>.filled(45, 145.0),
      ];
      expect(
          Calories.dailyEnergy(session,
                  profile: profile, hrmax: 187, restingHr: 60)!
              .active,
          closeTo(553.0, 5.0));
    });

    test('the day (exercise minutes) and the bout both cross the gate smoothly',
        () {
      // #43 made the day and the bout agree on WHERE the gate is. Inside a
      // workout neither may step there any more: 107 and 109 bpm used to differ
      // by 7x (1.2 vs 8 kcal/min), so a bout's total depended on how many
      // seconds fell on either side of one bpm value.
      const profile =
          WorkoutUserProfile(weightKg: 72, heightCm: 178, age: 34, sex: 'male');
      const hrmax = 184.2, rhr = 55.0;
      final gate = Calories.activeGateHr(hrmax, rhr)!;
      expect(gate, closeTo(106.68, 0.01));
      final ts = List<int>.generate(60, (i) => i);

      double day(double hr) => Calories.dailyEnergy(List<double>.filled(60, hr),
              profile: profile,
              hrmax: hrmax,
              restingHr: rhr,
              exerciseMinutes: List<bool>.filled(60, true))!
          .active;
      double bout(double hr) => Calories.estimateBoutCalories(
              ts, List<double>.filled(60, hr),
              profile: profile, hrmax: hrmax, restingHr: rhr)
          .kcal;

      // Continuous: 2 bpm apart is a couple of percent, not a multiple.
      expect(day(gate + 1) / day(gate - 1), lessThan(1.1));
      expect(bout(gate + 1) / bout(gate - 1), lessThan(1.1));
      // And exercise below the gate bills something above resting.
      expect(day(90), greaterThan(0));
      expect(bout(90), greaterThan(bout(rhr)));
      // At resting HR a bout bills the resting rate only.
      expect(bout(rhr),
          closeTo(Calories.restingKcalPerS(Calories.male, 72, 178, 34) * 60, 1e-6));
    });

    test('a minute outside a workout never bills from heart rate', () {
      const profile =
          WorkoutUserProfile(weightKg: 72, heightCm: 178, age: 34, sex: 'male');
      final hr = List<double>.filled(60, 130);
      final e = Calories.dailyEnergy(hr,
          profile: profile,
          hrmax: 184.2,
          restingHr: 55,
          exerciseMinutes: List<bool>.filled(60, false))!;
      expect(e.active, 0.0, reason: 'seated-style HR is not exertion');
      // The same minutes with measured steps are priced from the steps.
      final w = Calories.dailyEnergy(hr,
          profile: profile,
          hrmax: 184.2,
          restingHr: 55,
          cadenceSpmPerMin: List<double?>.filled(60, 80),
          exerciseMinutes: List<bool>.filled(60, false))!;
      expect(w.active, greaterThan(0));
      expect(w.walking, w.active);
    });

    test('light walking is priced per step and meets the cadence table', () {
      // ACSM: 0.5 kcal per kg per km. 72 kg at 100 spm with a 0.415 x height
      // stride is within a few percent of the table's 2 net METs.
      final basal = Calories.mifflinBmrKcalDay(72, 178, 34, 'male') / 1440;
      final w = Calories.walkingKcalPerMin(100, 72, 178, basal)!;
      expect(w, closeTo(2 * basal, 0.25 * basal));
      expect(Calories.walkingKcalPerMin(0, 72, 178, basal), isNull);
      // Never above the cadence table's own floor value.
      expect(Calories.walkingKcalPerMin(99, 72, 220, basal)!,
          lessThanOrEqualTo(2 * basal));
    });

    test('#43: the gate scales with the individual, not just with age', () {
      // 0.65·Tanaka is 135.2 − 0.455·age: it falls with age while resting HR
      // does not, so it drifted toward rest for the old (gate 11.5 bpm over
      // rest for a 70 y/o at RHR 68) and away from it for the young and fit
      // (50.2 bpm over rest at RHR 45). Against reserve, all three sit at the
      // same effort.
      expect(Calories.activeGateHr(159.0, 68.0), closeTo(104.4, 0.05));
      expect(Calories.activeGateHr(184.2, 55.0), closeTo(106.7, 0.05));
      expect(Calories.activeGateHr(190.5, 45.0), closeTo(103.2, 0.05));
      expect(Calories.activeHRRFraction, 0.40,
          reason: 'ACSM moderate floor: 40 % HRR ≡ 64 % HRmax');
    });

    group('walking cadence term (CADENCE-Adults)', () {
      // MOT-02 knowingly traded walking away: HR-flex bills nothing below the
      // ACSM moderate floor because Keytel has no fitted data there, and a
      // walk at 95 bpm added ZERO active kcal for its entire duration (edge
      // report: "Walking calories are not counted"). MT-05 established the
      // 1 Hz accel cannot fill that gap. MEASURED CADENCE can: it is the one
      // gait signal the platform actually has (the 100 Hz pedometer), and
      // CADENCE-Adults publishes the cadence↔MET line for exactly this
      // region. Minutes the HR gate refuses are billed from cadence instead —
      // never both, and never from a cadence nobody measured.
      const profile =
          WorkoutUserProfile(weightKg: 80, heightCm: 180, age: 30, sex: 'male');
      const hrmax = 190.0, rhr = 60.0;
      final basalPerMin =
          Calories.mifflinBmrKcalDay(80, 180, 30, 'male') / 1440.0;

      test('metFromCadenceSpm follows the published anchors', () {
        // Tudor-Locke 2019: heuristic thresholds 100/110/120/130 steps/min
        // for 3/4/5/6 METs. Linear between anchors, clamped at the ends of
        // the fitted range — 140 spm is running, and running bills by HR.
        expect(Calories.metFromCadenceSpm(100), closeTo(3.0, 1e-9));
        expect(Calories.metFromCadenceSpm(110), closeTo(4.0, 1e-9));
        expect(Calories.metFromCadenceSpm(120), closeTo(5.0, 1e-9));
        expect(Calories.metFromCadenceSpm(130), closeTo(6.0, 1e-9));
        expect(Calories.metFromCadenceSpm(140), closeTo(6.0, 1e-9));
        expect(Calories.metFromCadenceSpm(99.9), isNull,
            reason: 'below the moderate floor the study does not price it');
        expect(Calories.metFromCadenceSpm(double.nan), isNull);
      });

      test('a below-gate walk with measured cadence finally bills', () {
        // One hour at 95 bpm, 110 spm — the reported walk. HR-only: 0 kcal.
        final hr = List<double>.filled(60, 95.0);
        final cad = List<double?>.filled(60, 110.0);
        final without = Calories.dailyEnergy(hr,
            profile: profile, hrmax: hrmax, restingHr: rhr)!;
        expect(without.active, 0.0,
            reason: 'the HR gate alone still refuses — unchanged');
        final with_ = Calories.dailyEnergy(hr,
            profile: profile,
            hrmax: hrmax,
            restingHr: rhr,
            cadenceSpmPerMin: cad)!;
        // 4 METs → surplus (4−1)·basal per minute, 60 minutes.
        expect(with_.walking, closeTo(60 * 3 * basalPerMin, 0.5));
        expect(with_.active, closeTo(with_.walking, 1e-9),
            reason: 'no HR-billed minutes in this hour');
        expect(with_.total, closeTo(with_.basal + with_.active, 1e-6));
      });

      test('a minute the HR gate bills is never ALSO billed from cadence', () {
        final hr = List<double>.filled(60, 150.0); // above gate: HR bills
        final byHr = Calories.dailyEnergy(hr,
            profile: profile, hrmax: hrmax, restingHr: rhr)!;
        final both = Calories.dailyEnergy(hr,
            profile: profile,
            hrmax: hrmax,
            restingHr: rhr,
            cadenceSpmPerMin: List<double?>.filled(60, 120.0))!;
        expect(both.active, closeTo(byHr.active, 1e-9),
            reason: 'HR sees intensity cadence cannot; it wins the minute');
        expect(both.walking, 0.0);
      });

      test('an unmeasured or ambling minute stays basal', () {
        final hr = List<double>.filled(3, 95.0);
        final e = Calories.dailyEnergy(hr,
            profile: profile,
            hrmax: hrmax,
            restingHr: rhr,
            cadenceSpmPerMin: [null, 85.0, double.infinity])!;
        expect(e.walking, 0.0,
            reason: 'null = nobody measured; 85 spm = below the moderate '
                'floor; non-finite = not a measurement');
        expect(e.active, 0.0);
      });

      test('measured gait on an off-skin-HR minute still bills', () {
        // HR 0 (poor contact) while the pedometer counts a real walk: the
        // cadence measurement stands on its own. The HR branch already skips
        // the minute; the walking branch must not require an HR to exist.
        final e = Calories.dailyEnergy(List<double>.filled(30, 0.0),
            profile: profile,
            hrmax: hrmax,
            restingHr: rhr,
            cadenceSpmPerMin: List<double?>.filled(30, 105.0))!;
        expect(e.walking, closeTo(30 * 2.5 * basalPerMin, 0.5)); // 3.5 METs
      });

      test('a misaligned cadence series is a caller bug, said out loud', () {
        expect(
            () => Calories.dailyEnergy(List<double>.filled(10, 95.0),
                profile: profile,
                hrmax: hrmax,
                restingHr: rhr,
                cadenceSpmPerMin: List<double?>.filled(9, 110.0)),
            throwsArgumentError);
      });

      test('unusable anchors still abstain, cadence or not', () {
        // The contract is unchanged: no gate, no energy figure. Walking kcal
        // published alone would be a partial day wearing a whole day's key.
        expect(
            Calories.dailyEnergy(List<double>.filled(60, 95.0),
                profile: profile,
                hrmax: double.nan,
                restingHr: rhr,
                cadenceSpmPerMin: List<double?>.filled(60, 110.0)),
            isNull);
      });
    });

    test('an exercise block adds active calories on top of basal', () {
      final profile = const WorkoutUserProfile(
          weightKg: 80, heightCm: 180, age: 30, sex: 'male');
      final hr = [
        ...List<double>.filled(1380, 65.0),
        ...List<double>.filled(60, 150.0), // 1 h hard
      ];
      final e = Calories.dailyEnergy(hr,
          profile: profile, hrmax: 190, restingHr: 60)!;
      expect(e.active, greaterThan(300.0));
      expect(e.total, closeTo(e.basal + e.active, 1e-6));
    });

    test('an unusable anchor is NO gate, not a loose one', () {
      // `restingHr + 0.40·(hrmax − restingHr)` is NaN if either anchor is, and
      // `hr < NaN` is false for EVERY hr — so the day used to bill every single
      // minute at the Keytel active rate and publish a silently enormous kcal
      // figure instead of failing visibly.
      const profile =
          WorkoutUserProfile(weightKg: 80, heightCm: 180, age: 30, sex: 'male');
      final hr = List<double>.filled(1440, 70.0);
      final ts = List<int>.generate(60, (i) => i);

      for (final (hrmax, rhr) in [
        (190.0, double.nan),
        (double.nan, 60.0),
        (double.infinity, 60.0),
        (190.0, double.infinity),
        (190.0, 0.0), // a rest of zero is not a reserve anchor
        (190.0, -5.0),
        (190.0, 190.0), // no reserve at all
        (60.0, 190.0), // rest above the ceiling
      ]) {
        expect(Calories.activeGateHr(hrmax, rhr), isNull,
            reason: 'gate for hrmax=$hrmax rhr=$rhr');
        expect(
            Calories.dailyEnergy(hr,
                profile: profile, hrmax: hrmax, restingHr: rhr),
            isNull,
            reason: 'day for hrmax=$hrmax rhr=$rhr');
        // The bout keeps its documented 220/60 fallback — an unusable anchor is
        // an ABSENT anchor — and is flagged, which is what edge reads to decide
        // whether the kcal figure may be persisted at all.
        final bout = Calories.estimateBoutCalories(
            ts, List<double>.filled(60, 130.0),
            profile: profile, hrmax: hrmax, restingHr: rhr);
        expect(bout.usedDefaultAnchors, isTrue,
            reason: 'bout for hrmax=$hrmax rhr=$rhr');
        expect(bout.kcal.isFinite, isTrue,
            reason: 'bout for hrmax=$hrmax rhr=$rhr');
      }
    });

    test('a non-finite HR sample is dropped, not billed', () {
      const profile =
          WorkoutUserProfile(weightKg: 80, heightCm: 180, age: 30, sex: 'male');
      final clean = List<double>.filled(60, 150.0);
      final dirty = [...clean, double.nan, double.infinity];
      final a = Calories.dailyEnergy(clean,
          profile: profile, hrmax: 190, restingHr: 60)!;
      final b = Calories.dailyEnergy(dirty,
          profile: profile, hrmax: 190, restingHr: 60)!;
      expect(b.active, closeTo(a.active, 1e-9));

      final bout = Calories.estimateBoutCalories(
          List<int>.generate(dirty.length, (i) => i), dirty,
          profile: profile, hrmax: 190, restingHr: 60);
      expect(bout.kcal.isFinite, isTrue);
      expect(bout.usedDefaultAnchors, isFalse);
    });
  });

  group('Tier B — the floor must be FROZEN, not tracked', () {
    // PROVEN on 4 days of real substrate. A threshold derived from the signal
    // it thresholds cancels the trend it exists to report, unless frozen.
    List<MotionMinute> rowsOf(List<double> dyn) => [
          for (var i = 0; i < dyn.length; i++)
            MotionMinute(i * 60000.0, 60, 0.055, 0.01, 1.0, dyn[i])
        ];

    test('a FROZEN floor rises with activity; a recomputed one does not', () {
      // The day must be GRADED, not bimodal. Real activity does not scale a
      // fixed-size block: it lifts more of a continuous distribution above the
      // threshold, which is why the real-data proof moved 23 -> 254. A day made
      // of one constant-amplitude block would keep the frozen count pinned at
      // the block length for every k and this test would pass on a constant,
      // proving nothing.
      List<double> gradedDay(double k) => [
            for (var i = 0; i < 300; i++) (0.02 + i * 0.0016) * k,
          ];

      const frozen = 0.30;
      final frozenCounts = <int>[];
      final trackedCounts = <int>[];
      for (final k in const [1.0, 1.5, 2.0, 3.0]) {
        final d = gradedDay(k);
        frozenCounts.add(
            dailyActiveMinutes(rowsOf(d), personalDynFloorG: frozen)
                .value!
                .activeMinutes);
        // What a self-referential floor converges to: this day's own p90.
        final sorted = [...d]..sort();
        final p90 = sorted[(sorted.length * 0.9).floor()];
        trackedCounts.add(dailyActiveMinutes(rowsOf(d), personalDynFloorG: p90)
            .value!
            .activeMinutes);
      }

      // A frozen floor must STRICTLY rise — not merely "not fall".
      for (var i = 1; i < frozenCounts.length; i++) {
        expect(frozenCounts[i], greaterThan(frozenCounts[i - 1]),
            reason: 'frozen floor must report MORE as activity rises: '
                '$frozenCounts');
      }
      expect(frozenCounts.last, greaterThan((frozenCounts.first * 1.5).round()),
          reason: 'a 3x activity increase must move the number substantially, '
              'not by a rounding margin: $frozenCounts');

      // ...while a recomputed floor is FLAT across the same 3x change. That is
      // the bug freezing exists to fix.
      expect(trackedCounts.toSet().length, 1,
          reason: 'a recomputed floor reports the same number at 1x and 3x: '
              '$trackedCounts');
    });

    test('shouldRefreezeFloor only thaws on real scale changes', () {
      // Must NOT thaw for ordinary passage of time or behaviour change.
      expect(shouldRefreezeFloor(daysSinceFrozen: 200), isFalse);
      expect(shouldRefreezeFloor(daysSinceFrozen: 30, wearGapDays: 3), isFalse);
      // Must thaw for events that change the signal's scale.
      expect(shouldRefreezeFloor(daysSinceFrozen: 10, deviceChanged: true),
          isTrue);
      expect(
          shouldRefreezeFloor(daysSinceFrozen: 10, wristChanged: true), isTrue);
      expect(shouldRefreezeFloor(daysSinceFrozen: 10, wearGapDays: 45), isTrue);
      expect(shouldRefreezeFloor(daysSinceFrozen: 400), isTrue);
    });

    test('enrollment window is longer than the bare minimum for the median',
        () {
      expect(
          enrollmentDaysForFrozenFloor, greaterThan(personalDynFloorMinDays));
    });
  });
}
