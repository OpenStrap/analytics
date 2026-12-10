// Personal heart-rate -> energy line, learned from the wearer's own GPS walks
// and runs. Pure, dart:math only.
//
// WHY. Heart rate gives a fair group-level energy estimate and a poor
// individual one; individual calibration is what closes the gap (Ceesay 1989;
// Brage 2007). The classic calibration is a lab test. Walking and running have
// a published energy cost from speed (ACSM metabolic equations), and the app
// records GPS speed and heart rate for those sessions, so each minute of a
// GPS walk or run is one (heart rate, energy) pair for free.
//
// THE MODEL. Net energy above resting is taken to rise in proportion to heart
// rate above resting: `net kcal/min = slope x kg x (hr - restingHr)`. One free
// parameter, anchored at the real resting point (zero net energy at resting
// HR), so a handful of pairs is enough and the line cannot start at a made-up
// intercept. Slope is the through-origin least-squares fit, which needs only
// two running sums, so it folds in one session at a time and never rereads
// history.
//
// THE REFERENCE. ACSM level-ground equations, oxygen cost above rest:
//   walking  (speed 50-100 m/min):   0.1 ml O2 / kg / m
//   running  (speed >= 134 m/min):   0.2 ml O2 / kg / m
// at about 5 kcal per litre of O2, i.e. 0.0005 and 0.001 kcal per kg per metre.
// Between 100 and 134 m/min the two equations are not valid and the minute is
// skipped. Grade is not modelled, so a session with real climbing is skipped
// whole (a climb adds cost the flat equation does not know about, which would
// bias the slope low).
//
// WHAT IS A CHOICE, NOT A PUBLISHED NUMBER (all in [HrEnergyFit]): the first
// minutes of a session are dropped (heart rate lags the effort), a minute needs
// enough GPS and HR coverage, the climb ceiling, the minimum minutes before a
// fit is used, and the plausibility window. They are conservative gates, not
// tuned to anyone's data.

import 'dart:math' as math;

/// Running sums for the through-origin fit. [sxy] and [sxx] are over minutes
/// where x = HR above resting (bpm) and y = net kcal/min PER KG, so the fit
/// survives a change of body weight.
class HrEnergyFitStats {
  final int minutes;
  final double sxy;
  final double sxx;
  const HrEnergyFitStats({this.minutes = 0, this.sxy = 0, this.sxx = 0});

  HrEnergyFitStats plus(Iterable<({double x, double yPerKg})> pairs) {
    var n = minutes;
    var xy = sxy, xx = sxx;
    for (final p in pairs) {
      n++;
      xy += p.x * p.yPerKg;
      xx += p.x * p.x;
    }
    return HrEnergyFitStats(minutes: n, sxy: xy, sxx: xx);
  }

  Map<String, dynamic> toJson() => {'n': minutes, 'sxy': sxy, 'sxx': sxx};

  static HrEnergyFitStats fromJson(Map<String, dynamic>? j) => j == null
      ? const HrEnergyFitStats()
      : HrEnergyFitStats(
          minutes: (j['n'] as num?)?.toInt() ?? 0,
          sxy: (j['sxy'] as num?)?.toDouble() ?? 0,
          sxx: (j['sxx'] as num?)?.toDouble() ?? 0,
        );
}

class HrEnergyFit {
  /// Minutes of GPS-paced walking or running needed before the fit is used.
  static const int minMinutes = 60;

  /// The first minutes of a session are dropped: heart rate lags the effort.
  static const int warmupMin = 2;

  /// A minute needs this many seconds spanned by GPS fixes and this many HR
  /// samples to count.
  static const double minGpsSpanSec = 40;
  static const int minHrSamples = 30;

  /// GPS fixes with a worse horizontal accuracy (metres) are ignored.
  static const double maxAccuracyM = 30;

  /// A session whose smoothed climb exceeds this many metres per km is skipped.
  static const double maxClimbMPerKm = 30;

  /// Altitude changes smaller than this are noise, not climb.
  static const double climbHysteresisM = 5;

  /// ACSM validity windows, metres per minute.
  static const double walkMinMpm = 50, walkMaxMpm = 100, runMinMpm = 134;

  /// kcal per kg per metre above rest (0.1 / 0.2 ml O2 per kg per m, 5 kcal/L).
  static const double walkKcalPerKgM = 0.0005, runKcalPerKgM = 0.001;

  /// A fit whose implied VO2max falls outside this is not physiology and is
  /// refused rather than used (ml/kg/min).
  static const double vo2MinPlaus = 15, vo2MaxPlaus = 90;

  /// Net energy per kg per minute for a speed, or null when the speed is outside
  /// both ACSM equations' valid range.
  static double? netKcalPerKgMin(double speedMpm) {
    if (!speedMpm.isFinite) return null;
    if (speedMpm >= walkMinMpm && speedMpm <= walkMaxMpm) {
      return walkKcalPerKgM * speedMpm;
    }
    if (speedMpm >= runMinMpm) return runKcalPerKgM * speedMpm;
    return null;
  }

  static double _haversineM(double la1, double lo1, double la2, double lo2) {
    const r = 6371000.0;
    final p1 = la1 * math.pi / 180, p2 = la2 * math.pi / 180;
    final dp = p2 - p1, dl = (lo2 - lo1) * math.pi / 180;
    final a = math.pow(math.sin(dp / 2), 2) +
        math.cos(p1) * math.cos(p2) * math.pow(math.sin(dl / 2), 2);
    return 2 * r * math.asin(math.min(1.0, math.sqrt(a.toDouble())));
  }

  /// Positive climb in metres with hysteresis, so altitude jitter is not climb.
  static double climbM(List<double?> alt) {
    double? ref;
    var climb = 0.0;
    for (final a in alt) {
      if (a == null || !a.isFinite) continue;
      ref ??= a;
      if (a - ref >= climbHysteresisM) {
        climb += a - ref;
        ref = a;
      } else if (ref - a >= climbHysteresisM) {
        ref = a;
      }
    }
    return climb;
  }

  /// One session's (x, yPerKg) pairs: heart rate above resting against the net
  /// energy of the pace it was held at, one pair per whole minute.
  ///
  /// [fixTsSec]/[lat]/[lng]/[alt]/[accuracyM] are the route (same length,
  /// ascending); [hrTsSec]/[hrBpm] the heart rate (same length). Empty when the
  /// session climbs too much or nothing qualifies.
  static List<({double x, double yPerKg})> sessionPairs({
    required List<int> fixTsSec,
    required List<double> lat,
    required List<double> lng,
    required List<double?> alt,
    required List<double?> accuracyM,
    required List<int> hrTsSec,
    required List<int> hrBpm,
    required double restingHr,
  }) {
    final n = fixTsSec.length;
    if (n < 2 || hrTsSec.isEmpty || !restingHr.isFinite || restingHr <= 0) {
      return const [];
    }
    // Usable fixes only.
    final ok = <int>[
      for (var i = 0; i < n; i++)
        if (accuracyM[i] == null || accuracyM[i]! <= maxAccuracyM) i,
    ];
    if (ok.length < 2) return const [];
    var totalM = 0.0;
    final segs = <({int t0, int t1, double m})>[];
    for (var k = 1; k < ok.length; k++) {
      final a = ok[k - 1], b = ok[k];
      final dt = fixTsSec[b] - fixTsSec[a];
      if (dt <= 0 || dt > 20) continue; // a hole is not a segment
      final m = _haversineM(lat[a], lng[a], lat[b], lng[b]);
      segs.add((t0: fixTsSec[a], t1: fixTsSec[b], m: m));
      totalM += m;
    }
    if (segs.isEmpty || totalM < 200) return const [];
    if (climbM([for (final i in ok) alt[i]]) / (totalM / 1000) >
        maxClimbMPerKm) {
      return const [];
    }
    final start = fixTsSec[ok.first];

    // Per-minute distance and covered seconds, by epoch minute.
    final dist = <int, double>{}, span = <int, double>{};
    for (final s in segs) {
      final mid = (s.t0 + s.t1) ~/ 2 ~/ 60;
      dist[mid] = (dist[mid] ?? 0) + s.m;
      span[mid] = (span[mid] ?? 0) + (s.t1 - s.t0);
    }
    final hrSum = <int, double>{}, hrCnt = <int, int>{};
    for (var i = 0; i < hrTsSec.length; i++) {
      final b = hrBpm[i];
      if (b <= 0) continue;
      final m = hrTsSec[i] ~/ 60;
      hrSum[m] = (hrSum[m] ?? 0) + b;
      hrCnt[m] = (hrCnt[m] ?? 0) + 1;
    }
    final out = <({double x, double yPerKg})>[];
    for (final m in dist.keys) {
      if (m * 60 < start + warmupMin * 60) continue;
      final sp = span[m]!;
      final c = hrCnt[m] ?? 0;
      if (sp < minGpsSpanSec || c < minHrSamples) continue;
      final y = netKcalPerKgMin(dist[m]! / sp * 60);
      if (y == null) continue;
      final x = hrSum[m]! / c - restingHr;
      if (x <= 0) continue;
      out.add((x: x, yPerKg: y));
    }
    return out;
  }

  /// The fitted slope in kcal per kg per minute per bpm above resting, or null
  /// while there is too little data or the fit is not physiology.
  ///
  /// Implied VO2max = 3.5 + (net ml O2/kg/min at HRmax). A slope that implies a
  /// VO2max outside [vo2MinPlaus, vo2MaxPlaus] is refused.
  static double? slopePerKg(
    HrEnergyFitStats s, {
    required double restingHr,
    required double hrmax,
  }) {
    if (s.minutes < minMinutes || s.sxx <= 0) return null;
    final slope = s.sxy / s.sxx;
    if (!slope.isFinite || slope <= 0 || hrmax <= restingHr) return null;
    // net kcal/kg/min at HRmax -> ml O2/kg/min (5 kcal per litre of O2).
    final vo2 = 3.5 + slope * (hrmax - restingHr) / 0.005;
    return (vo2 >= vo2MinPlaus && vo2 <= vo2MaxPlaus) ? slope : null;
  }
}
