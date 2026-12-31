// MOTION — a step estimate from a device-reported motion summary.
//
// Not every wearable streams raw acceleration. Some reduce each short window
// (~10 s) on-device to a compact MOTION SUMMARY — a dominant stride cadence
// plus a handful of gait / amplitude / frequency descriptors — and report only
// that. This file turns such a summary into steps.
//
// The count itself is the textbook relation: over a window a cadence of f Hz
// is f steps per second, so
//
//     steps = cadence_Hz * window_seconds
//
// Raw cadence integration over-counts, because rhythmic NON-gait movement
// (fidgeting, a steady stir, transport vibration, irregular arm swing) also
// shows a dominant frequency. So the window's steps are scaled by a
// LOCOMOTION CONFIDENCE in 0..1 — a small gradient-boosted tree ensemble over
// the summary's descriptors ([kLocomotionTrees], trained offline to separate
// ambulation from other wrist/finger motion). Clean walking scores ~1.0 and
// leaves the count at cadence*seconds; non-gait motion is damped or zeroed.
//
// This is an ESTIMATE from a second-hand summary, never a per-step detector:
// we never see the individual steps, only the device's reduced descriptors.
// Absent a summary there is nothing to estimate from.

import 'dart:math' as math;

import '_locomotion_model.dart';

/// One device-reported motion-summary window. Fields are the descriptors the
/// locomotion-confidence model reads; units as the device reports them
/// (amplitudes in milli-g, frequencies in Hz, fractions in 0..1).
class MotionSummaryWindow {
  /// Dominant stride frequency over the window, in Hz.
  final double cadenceHz;

  /// Fraction of the window's amplitude attributable to a gait rhythm.
  final double gaitFraction;

  /// Fraction of amplitude at the stride frequency.
  final double strideAmpFraction;

  /// Total movement amplitude over the window, in milli-g.
  final double totalAmplitudeMg;

  /// Standard deviation of the summed acceleration, in milli-g.
  final double accelStdMg;

  /// Amplitude fraction of the strongest NON-gait rhythm.
  final double nonGaitAmpFraction;

  /// Frequency of the strongest non-gait rhythm, in Hz.
  final double nonGaitFreqHz;

  /// Seconds of the window that carried movement (0..windowSeconds).
  final double activeSeconds;

  /// Fraction of spectral energy in the high and mid frequency bins.
  final double freqBinHigh;
  final double freqBinMid;

  /// The device's own flag that the window's movement was regular/rhythmic.
  final bool regular;

  const MotionSummaryWindow({
    required this.cadenceHz,
    required this.gaitFraction,
    required this.strideAmpFraction,
    required this.totalAmplitudeMg,
    required this.accelStdMg,
    required this.nonGaitAmpFraction,
    required this.nonGaitFreqHz,
    required this.activeSeconds,
    required this.freqBinHigh,
    required this.freqBinMid,
    required this.regular,
  });
}

double _log10p1(double x) => math.log(x + 1.0) / math.ln10;

/// The feature vector the ensemble reads, in its trained column order.
List<double> _features(MotionSummaryWindow w) => <double>[
      w.regular ? 1.0 : 0.0,
      w.gaitFraction,
      w.strideAmpFraction,
      _log10p1(w.totalAmplitudeMg),
      _log10p1(w.accelStdMg),
      w.nonGaitAmpFraction,
      w.nonGaitFreqHz,
      math.min(w.activeSeconds, 10.0),
      w.freqBinHigh,
      w.freqBinMid,
      w.cadenceHz,
    ];

double _evalTree(List<double> tree, List<double> f) {
  var i = 0;
  while (tree[i * 5] != -1.0) {
    final feat = tree[i * 5].toInt();
    i = f[feat] <= tree[i * 5 + 1]
        ? tree[i * 5 + 2].toInt()
        : tree[i * 5 + 3].toInt();
  }
  return tree[i * 5 + 4];
}

/// How confidently [w] is locomotion, 0..1 (clamped a hair above 1 for the
/// rare over-shoot). ~1.0 for clean walking; low for non-gait movement.
double locomotionConfidence(MotionSummaryWindow w) {
  final f = _features(w);
  var s = kLocomotionInit;
  for (final tree in kLocomotionTrees) {
    s += kLocomotionLearningRate * _evalTree(tree, f);
  }
  return s.clamp(0.0, 1.1);
}

/// Estimated steps in one summary window: `cadence * seconds`, scaled by the
/// locomotion confidence so non-gait movement does not inflate it.
double windowSteps(MotionSummaryWindow w, {double windowSeconds = 10.0}) =>
    w.cadenceHz * windowSeconds * locomotionConfidence(w);

/// Estimated steps over a sequence of summary windows (e.g. a day), or null
/// when there are none — no summary is absent data, not a measured zero. A day
/// of supplied windows whose estimates are all zero still totals a real `0.0`.
double? summarySteps(Iterable<MotionSummaryWindow> windows,
    {double windowSeconds = 10.0}) {
  var total = 0.0;
  var any = false;
  for (final w in windows) {
    any = true;
    total += windowSteps(w, windowSeconds: windowSeconds);
  }
  return any ? total : null;
}
