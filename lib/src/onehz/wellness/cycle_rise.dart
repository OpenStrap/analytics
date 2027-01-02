// WELLNESS: when did she ovulate, and when does the next period start.
//
// After ovulation progesterone lifts the sleeping body a little: skin
// temperature (Shilaih et al. 2018, Biosci Rep), pulse (Shilaih et al. 2017,
// Sci Rep) and breathing (Goodale et al. 2019, J Med Internet Res). The phase
// that follows varies far less between cycles than the one before it (Lenton
// et al. 1984, BJOG; Fehring et al. 2006, JOGNN; Bull et al. 2019, npj Digit
// Med), so the next period is counted from the ovulation day.
//
// Her own cycle lengths give every possible ovulation day a chance. Each
// night's readings move those chances by a Bayes factor (Kass & Raftery 1995,
// JASA): "it rose after day o" against "it did not". Both sides may have any
// level, a steady slope and a wandering baseline, so a drift proves nothing.
//
// The sizes and weights below are ESTIMATES. Nothing here has been checked
// against ovulation measured in people who wore a band.

import 'dart:math' as math;

import '../util.dart';

/// What a nightly series measures. [counts] is a temperature in raw positive
/// device units: it is read only against her own night-to-night change.
enum CycleSignal {
  celsius(.33, .1, .08, 2, 25, 42.5),
  counts(1.4, .8, 1, 2, 0, 1e9),
  breathing(.35, .2, .25, 2, 5, 40),
  heartRate(1.8, .7, 1, 10, 25, 230);

  const CycleSignal(
      this.rise, this.spread, this.floor, this.ramp, this.low, this.high);

  /// Expected rise and how much it differs between women.
  final double rise, spread;

  /// Smallest night-to-night noise believed, and nights the rise takes.
  final double floor, ramp;

  /// Outside these it is not a reading of a living person.
  final double low, high;
}

/// First and last cycle day an ovulation is looked for.
const int cycleFirstOvulationDay = 7, cycleLastOvulationDay = 60;
const int _count = cycleLastOvulationDay - cycleFirstOvulationDay + 1;

// Her lengths differ by this many days before we know her; share of cycles that
// ovulate late; days from ovulation to the last day before the next period, and
// how much that differs.
const double _lengthSd = 2.9, _late = .15, _after = 13, _afterSd = 1.6;
// Nights are not independent, so evidence counts for less than its face value.
const double _weight = .8, _slope = 1 / 80;
// Confirming: nights that must pass, belief needed, and what the nights alone
// must say. One signal can be fooled by its surroundings (a new bedroom), so
// each has a limited say there.
const int _wait = 3;
const double _sure = .9, _proof = 1.15, _most = 2.5;
// How far the baseline may walk in a night, as a share of the noise, and the
// weight of each.
const _wander = [(0.0, 3.0), (.2, 1.0), (.5, 1.0), (1.2, 1.0), (3.0, 1.0)];

double _sq(num v) => math.exp(-.5 * v * v);

List<T> _lastSix<T>(List<T> h) => h.sublist(math.max(0, h.length - 6));

double _usual(List<int> all, double population, double k) {
  final h = _lastSix(all);
  if (h.isEmpty) return population;
  final m = median([for (final v in h) v.toDouble()])!;
  return (k * population + h.length * m) / (k + h.length);
}

double _lengthSpread(List<int> all) {
  final h = _lastSix(all), n = math.max(h.length - 1, 0);
  final m = h.isEmpty ? 0.0 : h.reduce((a, b) => a + b) / h.length;
  final ss = h.fold(0.0, (s, v) => s + (v - m) * (v - m));
  return math.sqrt((_lengthSd * _lengthSd + ss) / (1 + n));
}

/// Log Bayes factor of a rise after each possible ovulation day. [nights] is
/// one value per day, starting [lead] days before day 1 (the end of the cycle
/// before, which may or may not still be high). All zero under 8 nights.
List<double> cycleRiseEvidence(List<double?> nights, CycleSignal signal,
    {int lead = 0}) {
  final none = List.filled(_count, 0.0), d = <double>[];
  var y = <double>[];
  for (var i = 0; i < nights.length; i++) {
    final v = nights[i];
    if (v == null || !(v > signal.low && v < signal.high)) continue;
    d.add((i + 1 - lead).toDouble());
    y.add(v);
  }
  if (d.where((v) => v > 0).length < 8) return none;
  double wobble() {
    final z = [for (var i = 1; i < y.length; i++) y[i] - y[i - 1]];
    final m = median(z)!;
    return 1.4826 * median([for (final v in z) (v - m).abs()])! / math.sqrt2;
  }

  if (signal == CycleSignal.counts) {
    final w = wobble();
    if (!(w > 0)) return none; // stuck sensor: no unit to read it in
    y = [for (final v in y) v / w];
  }
  final n = y.length, s0 = math.max(signal.floor, wobble());
  y = [
    for (var i = 0; i < n; i++)
      () {
        final m = median(y.sublist(math.max(0, i - 3), math.min(n, i + 4)))!;
        return y[i].clamp(m - 2 * s0, m + 2 * s0).toDouble(); // fever, drinks
      }()
  ];

  // Shapes of a rise, the flat one last; and each again with a high start.
  final shapes = <List<double>>[
    for (var o = cycleFirstOvulationDay; o <= cycleLastOvulationDay; o++)
      [for (final v in d) ((v - o) / signal.ramp).clamp(0, 1).toDouble()],
    List.filled(n, 0.0),
  ];
  if (d.where((v) => v <= 0).length > 3) {
    for (final s in shapes.toList()) {
      shapes.add([
        for (var i = 0; i < n; i++) s[i] + (1 - d[i] / 3).clamp(0, 1).toDouble()
      ]);
    }
  }

  final a = signal.rise, prior = 1 / (signal.spread * signal.spread);
  final logs = <List<double>>[];
  for (final (r, mass) in _wander) {
    final s2 = 2 * s0 * s0 / (2 + r * r), sl = _slope * a * _slope * a;
    // Cholesky of the covariance of her nights.
    final l = [for (var i = 0; i < n; i++) List.filled(i + 1, 0.0)];
    var logDet = 0.0;
    for (var i = 0; i < n; i++) {
      for (var j = 0; j <= i; j++) {
        final ui = d[i] - d[0], uj = d[j] - d[0];
        var v = s2 * ((i == j ? 1 : 0) + r * r * uj) + sl * ui * uj;
        for (var k = 0; k < j; k++) {
          v -= l[i][k] * l[j][k];
        }
        l[i][j] = i == j ? math.sqrt(v) : v / l[j][j];
      }
      logDet += math.log(l[i][i]);
    }
    List<double> solve(List<double> b) {
      final z = List.filled(n, 0.0);
      for (var i = 0; i < n; i++) {
        var v = b[i];
        for (var k = 0; k < i; k++) {
          v -= l[i][k] * z[k];
        }
        z[i] = v / l[i][i];
      }
      return z;
    }

    double dot(List<double> p, List<double> q) {
      var s = 0.0;
      for (var i = 0; i < n; i++) {
        s += p[i] * q[i];
      }
      return s;
    }

    final one = solve(List.filled(n, 1.0)), oo = dot(one, one);
    List<double> levelled(List<double> b) {
      final z = solve(b), m = dot(z, one) / oo; // her level can be anything
      return [for (var i = 0; i < n; i++) z[i] - m * one[i]];
    }

    final zy = levelled(y), yy = dot(zy, zy);
    final base = math.log(mass) - logDet - .5 * math.log(oo) - .5 * yy;
    logs.add([
      for (final s in shapes)
        if (s.every((v) => v == 0))
          base // no rise
        else
          () {
            final zx = levelled(s), q = prior + dot(zx, zx);
            final m = dot(zx, zy) + a * prior;
            return base -
                .5 * a * a * prior +
                .5 * m * m / q -
                .5 * math.log(q / prior);
          }()
    ]);
  }
  final top = logs.expand((v) => v).reduce(math.max);
  final sum = List.filled(_count + 1, 0.0);
  for (final row in logs) {
    for (var i = 0; i < row.length; i++) {
      sum[i % (_count + 1)] += math.exp(row[i] - top);
    }
  }
  return [
    for (var i = 0; i < _count; i++)
      math.log(sum[i] + 1e-300) - math.log(sum[_count] + 1e-300)
  ];
}

/// A positive LH test on cycle day [positive]: ovulation follows in about a
/// day, nearly always within two (Behre et al. 2000, Hum Reprod). A tenth of the
/// weight (an estimate) is kept for tests that were wrong.
List<double> cycleTestEvidence(int positive) => [
      for (var o = cycleFirstOvulationDay; o <= cycleLastOvulationDay; o++)
        math.log(.9 * _sq(o - positive - 1) / 2.507 + .1 / _count)
    ];

/// What is believed about one cycle, in cycle days (day 1 = first bleeding).
class CycleBelief {
  CycleBelief._(this.evidence, this._dates, this._seen, this._tail);

  /// [lengths]: her earlier cycles, oldest first. [ovulated]: confirmed
  /// ovulation day and length of earlier cycles. [evidence]: from
  /// [cycleRiseEvidence], one list per signal. [test]: [cycleTestEvidence].
  factory CycleBelief(List<int> lengths, List<(int day, int length)> ovulated,
      List<List<double>> evidence,
      {List<double>? test}) {
    final tail = _usual([
      for (final (o, n) in ovulated)
        if (n - o >= 7 && n - o <= 19) n - o
    ], _after, 3);
    final mid = _usual(lengths, 29, 2) - tail, sd = _lengthSpread(lengths);
    final dates = [
      for (var o = cycleFirstOvulationDay; o <= cycleLastOvulationDay; o++)
        (1 - _late) * _sq((o - mid) / sd) / sd +
            _late * _sq((o - mid - 5) / 8) / 8
    ];
    final body = [
      for (var i = 0; i < _count; i++)
        _weight * evidence.fold(0.0, (s, e) => s + e[i]) + (test?[i] ?? 0)
    ];
    final top = body.reduce(math.max);
    final seen = [
      for (var i = 0; i < _count; i++) dates[i] * math.exp(body[i] - top)
    ];
    return CycleBelief._(evidence, dates, seen, tail);
  }

  final List<List<double>> evidence;
  final List<double> _dates, _seen;
  final double _tail;

  List<double> get _gap {
    final p = [for (var j = 1; j < 25; j++) _sq((j - _tail) / _afterSd)];
    final t = p.reduce((a, b) => a + b);
    return [for (final v in p) v / t];
  }

  /// Ovulation day, first day of the next period, and whether the nights
  /// confirm it, on the evening of cycle day [day] with no new period yet.
  ({int ovulation, int next, bool confirmed}) on(int day) {
    final gap = _gap, v = <double>[];
    for (var i = 0; i < _count; i++) {
      var open = 1e-4;
      for (var j = 1; j < 25; j++) {
        if (cycleFirstOvulationDay + i + j >= day) open += gap[j - 1];
      }
      v.add(_seen[i] * open);
    }
    final total = v.reduce((a, b) => a + b);
    var sum = 0.0, done = 0.0, dates = 0.0, said = 0.0;
    int? mid;
    for (var i = 0; i < _count; i++) {
      final o = cycleFirstOvulationDay + i;
      sum += v[i] / total;
      if (mid == null && sum >= .5) mid = o;
      if (o > day - _wait) continue;
      done += v[i] / total;
      dates += _dates[i];
      said += _dates[i] *
          math.exp(_weight *
              evidence.fold(0.0, (s, e) => s + math.min(e[i], _most)));
    }
    mid ??= cycleLastOvulationDay;
    return (
      ovulation: mid,
      next: math.max(day + 1, (mid + _tail + .5).floor() + 1),
      confirmed: done > _sure && dates > 0 && math.log(said / dates) > _proof,
    );
  }

  /// The likely days for the first day of the next period: the fewest that
  /// hold 65% of the belief, 75% before a cycle length is [known].
  /// It does not move just because she is still waiting.
  (int, int) nextRange({required bool known}) {
    final gap = _gap, p = List.filled(cycleLastOvulationDay + 26, 0.0);
    for (var i = 0; i < _count; i++) {
      for (var j = 1; j < 25; j++) {
        p[cycleFirstOvulationDay + i + j + 1] += _seen[i] * gap[j - 1];
      }
    }
    return _shortest(p, known ? .65 : .75);
  }

  /// The likely days for the ovulation: the fewest that hold 75% of the
  /// belief, 80% before a cycle length is [known]. [next]: first day of the
  /// next period, once it is logged.
  (int, int) ovulationRange({required bool known, int? next}) {
    final p = List.filled(cycleLastOvulationDay + 1, 0.0);
    for (var i = 0; i < _count; i++) {
      final o = cycleFirstOvulationDay + i;
      p[o] = next == null
          ? _seen[i]
          : _seen[i] * _sq((next - 1 - o - _tail) / _afterSd) + 1e-300;
    }
    return _shortest(p, known ? .75 : .8);
  }

  static (int, int) _shortest(List<double> p, double mass) {
    final need = mass * p.reduce((a, b) => a + b);
    var lo = 0, sum = 0.0, best = (0, p.length - 1);
    for (var hi = 0; hi < p.length; hi++) {
      sum += p[hi];
      while (sum - p[lo] >= need) {
        sum -= p[lo++];
      }
      if (sum >= need && hi - lo < best.$2 - best.$1) best = (lo, hi);
    }
    return best;
  }
}
