// MOTION — cadence-from-summary step estimate.
//
// The window count is cadence*seconds scaled by a locomotion-confidence tree
// ensemble. The golden fixture is 300 synthetic motion-summary windows paired
// with (a) the exact score the committed ensemble should produce (`expectedSteps`)
// and (b) a reference step model's output on the same window (`refSteps`), so
// this guards both the port's fidelity and the model's day-total accuracy.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/motion/cadence_steps.dart';

MotionSummaryWindow _win(Map<String, dynamic> m) => MotionSummaryWindow(
      cadenceHz: (m['cadenceHz'] as num).toDouble(),
      gaitFraction: (m['gaitFraction'] as num).toDouble(),
      strideAmpFraction: (m['strideAmpFraction'] as num).toDouble(),
      totalAmplitudeMg: (m['totalAmplitudeMg'] as num).toDouble(),
      accelStdMg: (m['accelStdMg'] as num).toDouble(),
      nonGaitAmpFraction: (m['nonGaitAmpFraction'] as num).toDouble(),
      nonGaitFreqHz: (m['nonGaitFreqHz'] as num).toDouble(),
      activeSeconds: (m['activeSeconds'] as num).toDouble(),
      freqBinHigh: (m['freqBinHigh'] as num).toDouble(),
      freqBinMid: (m['freqBinMid'] as num).toDouble(),
      regular: m['regular'] as bool,
    );

void main() {
  final golden = (jsonDecode(File('test/onehz/fixtures/cadence_steps_golden.json')
          .readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();

  test('known-answer: still vs clean walking', () {
    const still = MotionSummaryWindow(
        cadenceHz: 0.9,
        gaitFraction: 0.02,
        strideAmpFraction: 0.05,
        totalAmplitudeMg: 40,
        accelStdMg: 30,
        nonGaitAmpFraction: 0.1,
        nonGaitFreqHz: 3,
        activeSeconds: 1,
        freqBinHigh: 0.3,
        freqBinMid: 0.4,
        regular: false);
    const walk = MotionSummaryWindow(
        cadenceHz: 2.0,
        gaitFraction: 0.55,
        strideAmpFraction: 0.5,
        totalAmplitudeMg: 1800,
        accelStdMg: 900,
        nonGaitAmpFraction: 0.05,
        nonGaitFreqHz: 2,
        activeSeconds: 10,
        freqBinHigh: 0.2,
        freqBinMid: 0.6,
        regular: true);
    expect(locomotionConfidence(still), lessThan(0.3));
    expect(locomotionConfidence(walk), greaterThan(0.9));
    // clean walking stays at cadence*seconds (2 Hz * 10 s = 20)
    expect(windowSteps(walk), closeTo(20.0, 2.0));
    expect(windowSteps(still), lessThan(3.0));
  });

  test('port reproduces the committed ensemble window-for-window', () {
    for (final g in golden) {
      expect(windowSteps(_win(g)),
          closeTo((g['expectedSteps'] as num).toDouble(), 1e-3),
          reason: 'cadence=${g['cadenceHz']}');
    }
  });

  test('day-total estimate matches the reference step model within 2%', () {
    final our = summarySteps(golden.map(_win))!;
    final ref =
        golden.fold<double>(0, (a, g) => a + (g['refSteps'] as num).toDouble());
    expect((our - ref).abs() / ref, lessThan(0.02),
        reason: 'our=$our ref=$ref');
  });

  test('abstains on no summary: empty is null, a measured zero is 0', () {
    expect(summarySteps(const []), isNull);
    // a supplied non-gait window is a real, measured zero — not absent.
    const still = MotionSummaryWindow(
        cadenceHz: 0.9,
        gaitFraction: 0.0,
        strideAmpFraction: 0.0,
        totalAmplitudeMg: 0,
        accelStdMg: 0,
        nonGaitAmpFraction: 0,
        nonGaitFreqHz: 0,
        activeSeconds: 0,
        freqBinHigh: 0,
        freqBinMid: 0,
        regular: false);
    expect(summarySteps(const [still]), isNotNull);
    expect(summarySteps(const [still]), closeTo(0.0, 0.5));
  });
}
