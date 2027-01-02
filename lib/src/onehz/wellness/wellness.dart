// WELLNESS family barrel — temperature / anomaly / change-point / readiness.
//
// Built on the foundations (types/util/baseline/fusion) and clinical (cosinor,
// illness_cusum) layers. MED-tier, RELATIVE-honest methods:
//   - nightlySkinTemp      : the nightly skin-temp mean over the SETTLED part
//                            of the window + the settled fraction. THE producer
//                            every temp consumer should read; a warming strap
//                            is not a cold person. PER-FAMILY.
//   - tempCircadian        : relative skin-temp cosinor + IS/IV, PER-FAMILY
//                            (gen4 ADC vs gen5 centi-°C); M10/L5/RA withheld
//   - tempIllnessFlag      : Smarr nightly relative-temp z, CYCLE-AWARE
//   - CycleView            : next period and fertile days as ranges, ovulation
//                            day once her nights confirm it, what to ask today
//   - multivariateAnomaly  : robust Mahalanobis {RHR↑,HRV↓,temp↑,resp↑} + gates
//   - illnessWatch         : temp raised with RHR or resp, on the first night
//   - cusumChangePoints    : online two-sided CUSUM change detector
//   - segmentChangePoints  : offline binary-segmentation (BIC, min-seg ≥7)
//   - readinessComposite   : ★ CANONICAL recovery/readiness — glass-box weighted
//                            readiness (personal-baseline z-scores) w/ "why"
//                            breakdown. The single headline (ARCHITECTURE_V2).
//
// Honesty: relative temp only (no °C/fever); illness flag cycle-aware; anomaly
// detectors persistence-gated so they don't cry wolf (illnessWatch is not, it
// needs two signals instead); readiness weights disclosed.
library wellness;

// Re-export the shared types/util this family's public API surfaces (Metric,
// Driver, Tier, AdcSample, AccelSample, NightlyRecord, round6…) so callers can
// depend on just this barrel.
export '../types.dart';
export '../util.dart';
// tempCircadian dispatches on device family, so its callers need the seam.
export '../device.dart';

export 'temp_circadian.dart';
export 'temp_health.dart';
export 'cycle_rise.dart';
export 'cycle_engine.dart';
export 'anomaly.dart';
export 'illness_watch.dart';
export 'changepoint.dart';
export 'readiness_composite.dart';
