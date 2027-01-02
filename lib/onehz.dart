/// openstrap_analytics — 1 Hz-native physiological analytics family.
///
/// The old minute-resolution library that used to live alongside this one has
/// been removed; this is the only analytics library in the package now.
/// Operates on the always-on 1 Hz substrate (beat-to-beat RR, 1 Hz HR, 1 Hz
/// tri-axial accel, relative-ADC channels) per docs/ALGORITHM_CATALOG_1HZ.md.
///
/// Honesty ceilings are enforced in code: PRV not ECG-HRV; relative signals
/// carry no absolute %/°C; absent input => null + confidence 0 (never a
/// heuristic fallback); every Metric carries tier + confidence + inputs_used.
library onehz;

// Layer: input types & math.
export 'src/onehz/types.dart';
export 'src/onehz/util.dart';
// Per-device dispatch seam: unknown family refuses, never falls back to gen4.
export 'src/onehz/device.dart';

// Layer 0: foundations.
export 'src/onehz/foundations/rr_correction.dart';
export 'src/onehz/foundations/rr_correction_stream.dart';
export 'src/onehz/foundations/baseline.dart';
export 'src/onehz/foundations/ewma_baselines.dart';
export 'src/onehz/foundations/fusion.dart';

// Tier-1 clinical.
export 'src/onehz/clinical/hrv_time.dart';
export 'src/onehz/clinical/rmssd_gate.dart' show SleepMotion;
export 'src/onehz/clinical/hrv_freq.dart';
export 'src/onehz/clinical/prsa.dart';
export 'src/onehz/clinical/nocturnal.dart';
export 'src/onehz/clinical/illness_cusum.dart';
export 'src/onehz/clinical/readiness_lnrmssd.dart'
    hide readinessLnRmssdFromSuffix;
export 'src/onehz/clinical/cosinor.dart';
export 'src/onehz/clinical/load_trimp.dart';
export 'src/onehz/clinical/stress_si.dart';
export 'src/onehz/clinical/daytime_stress.dart';
export 'src/onehz/clinical/resilience.dart';
export 'src/onehz/clinical/irregular_rhythm.dart';
export 'src/onehz/clinical/irregular_rhythm_state.dart';
export 'src/onehz/clinical/irregular_diagnostics.dart'
    hide diagnosticArtifactFraction;
export 'src/onehz/clinical/cardiac_coherence.dart';
export 'src/onehz/clinical/vo2max.dart';
export 'src/onehz/clinical/vo2max_standing.dart';

// Metric families (each a self-contained barrel over the foundations + clinical).
export 'src/onehz/sleep/sleep.dart';
export 'src/onehz/respiration/respiration.dart';
export 'src/onehz/motion/motion.dart';
export 'src/onehz/motion/cadence_steps.dart';
export 'src/onehz/workout/workout.dart';
export 'src/onehz/wellness/wellness.dart';
export 'src/onehz/human/human.dart';

export 'src/onehz/incremental.dart';

// Calculation-group registry (design 06): the groups this package declares.
export 'src/onehz/registry/group_registry.dart';
