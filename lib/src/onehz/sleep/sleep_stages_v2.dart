// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A second way to sort a night's sleep into light, deep and REM. Opt in: it
// replaces nothing. It starts from labels another stager already made and keeps
// every wake and unobserved second of them, so time asleep cannot move.
//
// Per 30 s it looks at heart rate, beat-to-beat variation, breathing (from the
// beats and from the small movement of a still wrist) and the time since the
// last movement, each against the person's own night. Two weighted sums follow,
// "is this REM" and "if not, is this deep", and a stay-or-change pass over the
// night picks the sequence.
//
// References: Task Force 1996 (RMSSD, LF/HF); Redmond & Heneghan
// 2006 (cardiorespiratory sleep staging); Leube et al. 2020 (breathing from a
// wrist accelerometer); Viterbi 1967 (sequence). The weights
// are constants fitted on public sleep-lab recordings; labels are an ESTIMATE,
// not a PSG score.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../util.dart';

/// Share of the night the beats must cover for [sleepStagesV2] to answer.
const double kStagesV2MinBeatCoverage = 0.7;

const int _epoch = 30;

// signal: (REM weight, deep weight). Order is the order of [_signals].
const List<(double, double)> _w = [
  (-0.07681, 0.2408), // movement
  (0.2331, 0.5949), // time since movement
  (0.442, 0.4065), // HR, 11 epochs
  (0.3958, -0.06276), // HR spread, 7 epochs
  (-0.3121, 0.03884), // RMSSD
  (-0.08374, -0.2037), // LF/HF, 11 epochs
  (-1.893, 1.393), // how much of the breathing band is one peak
  (0.07221, 0.06079), // ln RMSSD
  (0.1239, -0.141), // hours in
  (-0.5136, 0.6579), // first cycle
  (0.4122, 0.06575), // RMSSD above the night's usual
  (0.004491, -0.225), // RMSSD x hours
  (-1.066, 0.3168), // HR spread above usual, 21 epochs
  (-0.1256, -0.6141), // HR spread 2 min ago
  (0.02256, -0.4778), // HR spread 8 min ago
  (-0.4738, -0.1328), // HR, 61 epochs
  (-0.959, -0.4874), // HR against 20 min median, 61 epochs
  (0.9049, -0.07559), // HR spread, 21 epochs
  (1.045, -0.1344), // HR spread, 61 epochs
  (0.427, -0.8347), // HR jumps, 21 epochs
  (1.56, -1.132), // HR jumps, 61 epochs
  (-0.4784, 0.7047), // SDNN, 61 epochs
  (-0.6902, -0.04826), // breathing peak, 21 epochs
  (-0.6677, 0.1571), // breathing peak, 61 epochs
  (-0.04561, -0.4349), // SDNN/RMSSD over 2 min, 21 epochs
  (-0.3582, -0.2124), // median beat change over 2 min, 21 epochs
  (-0.3018, 0.06787), // HR spread squared
];
const double _remBias = -1.6712, _deepBias = -3.8137;

// Breathing seen in a still wrist, REM only.
const List<double> _breathW = [-0.1219, 0.02798, -0.2927, 0.02628];

// ln odds of light, deep, REM following light, deep, REM.
const List<List<double>> _step = [
  [-0.058, -3.531, -3.602],
  [-2.617, -0.077, -6.584],
  [-2.507, -8.776, -0.085],
];

const List<String> _names = ['light', 'deep', 'rem'];

/// [labels] with its asleep seconds re-sorted into 'light' | 'deep' | 'rem'.
///
/// [labels] holds one entry per second from [onsetSec] ('wake', 'light', 'deep',
/// 'rem', 'nrem' or 'unobserved'). Wake and unobserved seconds come back as they
/// were. [tsSec], [hr], [ax], [ay], [az] are parallel 1 Hz rows (hr 0 = none,
/// 0,0,0 = no movement reading); [rrTsMs] is the time each beat in [rrMs] ended,
/// each beat once: two in one whole-second stamp may be the same length, so
/// repeats cannot be told from real beats here.
///
/// Null when the beats cover under [kStagesV2MinBeatCoverage] of the night, it
/// is under an hour long, or nothing in it is asleep: keep the old labels.
List<String>? sleepStagesV2({
  required List<String> labels,
  required int onsetSec,
  required List<int> tsSec,
  required List<num> hr,
  required List<double> ax,
  required List<double> ay,
  required List<double> az,
  required List<double> rrMs,
  required List<double> rrTsMs,
}) {
  if (hr.length != tsSec.length ||
      ax.length != tsSec.length ||
      ay.length != tsSec.length ||
      az.length != tsSec.length ||
      rrMs.length != rrTsMs.length) {
    throw ArgumentError('rows must be parallel');
  }
  final n = labels.length ~/ _epoch;
  if (n < 120) return null;

  final order = [
    for (var i = 0; i < rrMs.length; i++)
      if (rrMs[i] >= 250 && rrMs[i] <= 2400 && rrTsMs[i].isFinite) i
  ]..sort((a, b) {
      final c = rrTsMs[a].compareTo(rrTsMs[b]);
      return c != 0 ? c : a.compareTo(b);
    });
  final bt = Float64List(order.length), rr = Float64List(order.length);
  for (var i = 0; i < order.length; i++) {
    bt[i] = rrTsMs[order[i]] / 1000 - onsetSec;
    rr[i] = rrMs[order[i]].roundToDouble();
  }
  rebuildBeatTimes(bt, rr);
  var covered = 0.0;
  for (var i = 0; i < bt.length; i++) {
    if (bt[i] >= 0 && bt[i] <= labels.length) covered += rr[i] / 1000;
  }
  if (covered < kStagesV2MinBeatCoverage * labels.length) return null;

  final beats = _beatSignals(bt, rr, n);
  final hrE = beats[0];
  _fillHr(hrE, onsetSec, tsSec, hr);
  if (hrE.where((v) => v.isFinite).length < kStagesV2MinBeatCoverage * n) {
    return null;
  }
  final (move, since) = _movement(onsetSec, tsSec, ax, ay, az, n);
  final f = _signals(beats, move, since, n);
  final br = _breathing(onsetSec, tsSec, ax, ay, az, n);

  final asleep = List<bool>.filled(n, false);
  for (var i = 0; i < n * _epoch; i++) {
    if (_isSleep(labels[i])) asleep[i ~/ _epoch] = true;
  }
  final at = [
    for (var i = 0; i < n; i++)
      if (asleep[i]) i
  ];
  if (at.isEmpty) return null;
  final cost = [
    for (final i in at)
      () {
        var r = _remBias, d = _deepBias;
        for (var k = 0; k < _w.length; k++) {
          r += _w[k].$1 * f[k][i];
          d += _w[k].$2 * f[k][i];
        }
        for (var k = 0; k < _breathW.length; k++) {
          r += _breathW[k] * br[k][i];
        }
        return [
          _lnSigmoid(-r) + _lnSigmoid(-d),
          _lnSigmoid(-r) + _lnSigmoid(d),
          _lnSigmoid(r),
        ];
      }()
  ];
  final path = _bestPath(cost);
  final stage = List<int>.filled(n, 0);
  var p = 0;
  for (var i = 0; i < n; i++) {
    if (asleep[i]) stage[i] = path[p++];
  }
  // Under 30 s is left at the end: it goes with the last epoch.
  final tail = path.last;
  return [
    for (var i = 0; i < labels.length; i++)
      _isSleep(labels[i])
          ? _names[i < n * _epoch ? stage[i ~/ _epoch] : tail]
          : labels[i]
  ];
}

bool _isSleep(String l) =>
    l == 'light' || l == 'deep' || l == 'rem' || l == 'nrem';

/// A movement reading: 0,0,0 is the band's "none".
bool _read(double x, double y, double z) =>
    (x != 0 || y != 0 || z != 0) && (x + y + z).isFinite;

double _lnSigmoid(double x) =>
    x < 0 ? x - math.log(1 + math.exp(x)) : -math.log(1 + math.exp(-x));

List<int> _bestPath(List<List<double>> cost) {
  var s = [...cost.first];
  final back = <List<int>>[];
  for (var i = 1; i < cost.length; i++) {
    final b = List<int>.filled(3, 0), t = List<double>.filled(3, 0);
    for (var to = 0; to < 3; to++) {
      var best = double.negativeInfinity;
      for (var from = 0; from < 3; from++) {
        final v = s[from] + _step[from][to];
        if (v > best) {
          best = v;
          b[to] = from;
        }
      }
      t[to] = best + cost[i][to];
    }
    back.add(b);
    s = t;
  }
  var k = 0;
  for (var i = 1; i < 3; i++) {
    if (s[i] > s[k]) k = i;
  }
  final out = List<int>.filled(cost.length, k);
  for (var i = cost.length - 1; i > 0; i--) {
    out[i - 1] = k = back[i - 1][k];
  }
  return out;
}

int _lower(Float64List xs, double v) {
  var lo = 0, hi = xs.length;
  while (lo < hi) {
    final m = (lo + hi) >> 1;
    xs[m] < v ? lo = m + 1 : hi = m;
  }
  return lo;
}

/// Stamps are often whole seconds, or off by part of a beat where two records
/// meet. When few beats line up with their stamps, add the beats up instead and
/// let the stamp only steer the run, or restart it after a gap.
void rebuildBeatTimes(Float64List bt, Float64List rr) {
  var line = 0;
  for (var i = 1; i < bt.length; i++) {
    if (((bt[i] - bt[i - 1]) * 1000 - rr[i]).abs() < 60) line++;
  }
  if (bt.length < 2 || line >= .8 * (bt.length - 1)) return;
  for (var i = 1; i < bt.length; i++) {
    final next = bt[i - 1] + rr[i] / 1000, off = bt[i] - next;
    bt[i] = math.max(bt[i - 1], off.abs() > 1.5 ? bt[i] : next + .02 * off);
  }
}

Float64List _nan(int n) => Float64List(n)..fillRange(0, n, double.nan);

/// Per epoch: HR, then over 5 min ln RMSSD, ln SDNN, ln LF/HF and the share of
/// the breathing band in its peak, then over 2 min ln RMSSD, ln SDNN and the ln
/// median beat change. NaN where there are too few beats.
List<Float64List> _beatSignals(Float64List bt, Float64List rr, int n) {
  final o = List.generate(8, (_) => _nan(n));
  for (var k = 0; k < n; k++) {
    final mid = k * _epoch + 15.0;
    final a = _lower(bt, mid - 15), b = _lower(bt, mid + 15);
    if (b - a >= 8) {
      var s = 0.0;
      for (var i = a; i < b; i++) {
        s += rr[i];
      }
      o[0][k] = 60000 * (b - a) / s;
    }
    for (final w in const [150, 60]) {
      final a = _lower(bt, mid - w), b = _lower(bt, mid + w), m = b - a;
      if (m < w * .35) continue;
      // Only beats that touch count as neighbours.
      final dd = <double>[];
      for (var i = a + 1; i < b; i++) {
        if (((bt[i] - bt[i - 1]) * 1000 - rr[i]).abs() < 60) {
          dd.add(rr[i] - rr[i - 1]);
        }
      }
      if (dd.length < w * .25) continue;
      var sq = 0.0;
      for (final d in dd) {
        sq += d * d;
      }
      final lnR = math.log(math.sqrt(sq / dd.length) + 3);
      final lnS = math.log(stddevPop(rr.sublist(a, b))! + 3);
      if (w == 60) {
        o[5][k] = lnR;
        o[6][k] = lnS;
        o[7][k] = math.log(median([for (final d in dd) d.abs()])! + 2);
        continue;
      }
      o[1][k] = lnR;
      o[2][k] = lnS;
      final sp = _beatSpectrum(bt, rr, a, b);
      if (sp != null) {
        o[3][k] = sp.$1;
        o[4][k] = sp.$2;
      }
    }
  }
  return o;
}

/// ln LF/HF and the share of HF within 0.025 Hz of its peak, beats at 4 Hz.
(double, double)? _beatSpectrum(
    Float64List bt, Float64List rr, int a, int b) {
  final m = ((bt[b - 1] - bt[a]) / .25).ceil();
  if (m < 90) return null;
  final s = Float64List(m);
  for (var i = 0, j = a; i < m; i++) {
    final t = bt[a] + i * .25;
    while (j + 1 < b - 1 && bt[j + 1] <= t) {
      j++;
    }
    final gap = bt[j + 1] - bt[j];
    s[i] = gap > 0 ? rr[j] + (rr[j + 1] - rr[j]) * (t - bt[j]) / gap : rr[j];
  }
  final x = Float64List(m);
  var run = 0.0;
  for (var i = 0; i < math.min(40, m); i++) {
    run += s[i];
  }
  for (var i = 0; i < m; i++) {
    if (i + 40 < m) run += s[i + 40];
    if (i - 41 >= 0) run -= s[i - 41];
    x[i] = s[i] - run / 81;
  }
  final mu = mean(x)!;
  for (var i = 0; i < m; i++) {
    x[i] = (x[i] - mu) * (.5 - .5 * math.cos(2 * math.pi * i / (m - 1)));
  }
  final size = math.max(1024, m);
  var lf = 0.0, hf = 0.0, top = -1.0, peak = 0.0;
  final hp = <(double, double)>[];
  for (var k = (.04 * size * .25).floor(); k <= .45 * size * .25; k++) {
    final f = k / (size * .25);
    if (f <= .04 || f >= .45) continue;
    final v = _power(x, k, size);
    if (f < .15) {
      lf += v;
    } else if (f > .15) {
      hf += v;
      hp.add((f, v));
      if (v > top) {
        top = v;
        peak = f;
      }
    }
  }
  if (!(hf > 0) || !(lf > 0)) return null;
  var near = 0.0;
  for (final (f, v) in hp) {
    if ((f - peak).abs() < .025) near += v;
  }
  return (math.log(lf / hf), near / hf);
}

/// Power of [x], zero padded to [size], at bin [k].
double _power(Float64List x, int k, int size) {
  final c = 2 * math.cos(2 * math.pi * k / size);
  var p = 0.0, q = 0.0;
  for (var i = 0; i < x.length; i++) {
    final t = x[i] + c * p - q;
    q = p;
    p = t;
  }
  return p * p + q * q - c * p * q;
}

/// Epochs with too few beats take the band's own HR.
void _fillHr(Float64List e, int onset, List<int> ts, List<num> hr) {
  final sum = Float64List(e.length), cnt = List<int>.filled(e.length, 0);
  for (var i = 0; i < ts.length; i++) {
    final k = ts[i] - onset;
    if (k < 0 || k >= e.length * _epoch || hr[i] <= 25) continue;
    sum[k ~/ _epoch] += hr[i];
    cnt[k ~/ _epoch]++;
  }
  for (var k = 0; k < e.length; k++) {
    if (!e[k].isFinite && cnt[k] > 4) e[k] = sum[k] / cnt[k];
  }
}

/// ln movement per epoch, and ln epochs since the last clear one. Movement is
/// counted above the night's own quiet floor.
(Float64List, Float64List) _movement(int onset, List<int> ts, List<double> ax,
    List<double> ay, List<double> az, int n) {
  final at = <int>[], d = <double>[];
  int? last;
  for (var i = 0; i < ts.length; i++) {
    final k = ts[i] - onset;
    if (k < 0 || k >= n * _epoch) continue;
    if (!_read(ax[i], ay[i], az[i])) continue;
    if (last != null && ts[i] - ts[last] == 1) {
      final x = ax[i] - ax[last], y = ay[i] - ay[last], z = az[i] - az[last];
      at.add(k ~/ _epoch);
      d.add(math.min(1, math.sqrt(x * x + y * y + z * z)));
    }
    last = i;
  }
  final floor = percentile(d, 30) ?? 0;
  final sum = Float64List(n), top = Float64List(n), cnt = List.filled(n, 0);
  for (var i = 0; i < d.length; i++) {
    cnt[at[i]]++;
    final x = d[i] - 2 * floor;
    if (x <= .03) continue;
    sum[at[i]] += x;
    top[at[i]] = math.max(top[at[i]], x);
  }
  final move = _nan(n), since = Float64List(n);
  var c = 99;
  for (var k = 0; k < n; k++) {
    final seen = cnt[k] >= 10;
    if (seen) move[k] = math.log(sum[k] / cnt[k] + .0005) + 7.6;
    c = seen && top[k] > .06 ? 0 : c + 1;
    since[k] = math.log(1 + math.min(c, 40));
  }
  return (move, since);
}

/// Mean (or spread) of the finite values in a centred window; NaN when none.
Float64List _roll(Float64List x, int win, {bool spread = false}) {
  final n = x.length, h = win ~/ 2, o = _nan(n);
  for (var i = 0; i < n; i++) {
    var s = 0.0, c = 0;
    final a = math.max(0, i - h), b = math.min(n - 1, i + h);
    for (var j = a; j <= b; j++) {
      if (x[j].isFinite) {
        s += x[j];
        c++;
      }
    }
    if (c == 0) continue;
    final m = s / c;
    if (!spread) {
      o[i] = m;
      continue;
    }
    var v = 0.0;
    for (var j = a; j <= b; j++) {
      if (x[j].isFinite) v += (x[j] - m) * (x[j] - m);
    }
    o[i] = math.sqrt(v / c);
  }
  return o;
}

/// Against the night's own median and spread, held to +-6; 0 where unknown.
Float64List _own(Float64List x) {
  final s = [
    for (final v in x)
      if (v.isFinite) v
  ]..sort();
  final o = Float64List(x.length);
  if (s.isEmpty) return o;
  final m = percentileSorted(s, 50)!;
  final w = (percentileSorted(s, 75)! - percentileSorted(s, 25)!) / 1.349;
  for (var i = 0; i < o.length; i++) {
    if (x[i].isFinite) o[i] = ((x[i] - m) / (w + 1e-9)).clamp(-6.0, 6.0);
  }
  return o;
}

Float64List _map(Float64List x, double Function(double v, int i) f) =>
    Float64List.fromList([for (var i = 0; i < x.length; i++) f(x[i], i)]);

double _known(double v) => v.isFinite ? v : 0;

List<Float64List> _signals(
    List<Float64List> b, Float64List move, Float64List since, int n) {
  final hr = b[0];
  final around = _nan(n);
  for (var i = 0; i < n; i++) {
    final v = [
      for (var j = math.max(0, i - 20); j <= math.min(n - 1, i + 20); j++)
        if (hr[j].isFinite) hr[j]
    ];
    if (v.isNotEmpty) around[i] = hr[i] - median(v)!;
  }
  final spread7 = _own(
      _map(_roll(hr, 7, spread: true), (v, _) => math.log(v + .3)));
  final spread21 = _own(
      _map(_roll(hr, 21, spread: true), (v, _) => math.log(v + .3)));
  final jump = _own(_map(hr,
      (v, i) => math.log((i == 0 ? 0.0 : (v - hr[i - 1]).abs()) + .5)));
  final hr3 = _own(_roll(hr, 3)), dev = _own(around);
  final rm = _own(b[1]), sd = _own(b[2]), res = _own(b[4]);
  final rs2 = _own(_map(b[6], (v, i) => v - b[5][i])), md2 = _own(b[7]);
  Float64List ago(Float64List x, int e) =>
      _map(x, (_, i) => x[math.max(0, i - e)]);
  final hours = Float64List(n);
  for (var i = 0; i < n; i++) {
    hours[i] = math.min(i / 120, 9);
  }
  return [
    _map(move, (v, _) => _known(v)),
    since,
    _own(_roll(hr, 11)),
    spread7,
    rm,
    _own(_roll(b[3], 11)),
    _map(b[4], (v, _) => _known(v)),
    _map(b[1], (v, _) => _known(v)),
    hours,
    _map(hours, (h, _) => math.exp(-math.pow((h - 1.2) / 1.2, 2))),
    _map(rm, (v, _) => math.max(v, 0)),
    _map(rm, (v, i) => v * hours[i] / 4),
    _map(spread21, (v, _) => math.max(v, 0)),
    ago(spread7, 4),
    ago(spread7, 16),
    _roll(hr3, 61),
    _roll(dev, 61),
    _roll(spread7, 21),
    _roll(spread7, 61),
    _roll(jump, 21),
    _roll(jump, 61),
    _roll(sd, 61),
    _roll(res, 21),
    _roll(res, 61),
    _roll(rs2, 21),
    _roll(md2, 21),
    _map(spread7, (v, _) => v * v),
  ];
}

/// Breathing in a still wrist: how sharp its peak is and how much its rate
/// wanders, over 9 and 31 epochs. 0 where the wrist moved or was not read.
List<Float64List> _breathing(int onset, List<int> ts, List<double> ax,
    List<double> ay, List<double> az, int n) {
  const win = 120, size = 256;
  final total = n * _epoch, src = [ax, ay, az];
  final sec = List.generate(3, (_) => _nan(total));
  for (var i = 0; i < ts.length; i++) {
    final k = ts[i] - onset;
    if (k < 0 || k >= total) continue;
    if (!_read(ax[i], ay[i], az[i])) continue;
    for (var c = 0; c < 3; c++) {
      sec[c][k] = src[c][i];
    }
  }
  final sharp = _nan(n), rate = _nan(n);
  final x = Float64List(win), y = Float64List(win);
  for (var k = 0; k < n; k++) {
    final a = (k * _epoch - 45).clamp(0, total - win);
    var seen = 0;
    for (var i = 0; i < win; i++) {
      if (sec[0][a + i].isFinite) seen++;
    }
    if (seen < .9 * win) continue;
    var best = -1.0, bestRate = 0.0, still = true;
    for (var c = 0; c < 3 && still; c++) {
      _fillGaps(sec[c], a, x);
      for (var i = 1; i < win; i++) {
        if ((x[i] - x[i - 1]).abs() > .06) still = false;
      }
      if (!still) break;
      for (var i = 0; i < win; i++) {
        var s = 0.0;
        for (var j = i - 7; j <= i + 7; j++) {
          s += x[j.clamp(0, win - 1)];
        }
        y[i] = (x[i] - s / 15) *
            (.5 - .5 * math.cos(2 * math.pi * i / (win - 1)));
      }
      // 0.12-0.45 Hz
      final p = [for (var b = 31; b <= 115; b++) _power(y, b, size)];
      var top = 0;
      var sum = 0.0;
      for (var i = 0; i < p.length; i++) {
        sum += p[i];
        if (p[i] > p[top]) top = i;
      }
      var near = 0.0;
      for (var i = math.max(0, top - 2);
          i <= math.min(p.length - 1, top + 2);
          i++) {
        near += p[i];
      }
      final s = near / (sum + 1e-12);
      if (s > best) {
        best = s;
        bestRate = (31 + top) / size;
      }
    }
    if (!still) continue;
    sharp[k] = best;
    rate[k] = bestRate;
  }
  return [
    _own(_roll(sharp, 9)),
    _own(_roll(rate, 9, spread: true)),
    _own(_roll(sharp, 31)),
    _own(_roll(rate, 31, spread: true)),
  ];
}

void _fillGaps(Float64List src, int from, Float64List out) {
  int? last;
  for (var i = 0; i < out.length; i++) {
    final v = src[from + i];
    if (!v.isFinite) continue;
    out[i] = v;
    final gapFrom = last == null ? 0 : last + 1;
    for (var j = gapFrom; j < i; j++) {
      out[j] = last == null
          ? v
          : out[last] + (v - out[last]) * (j - last) / (i - last);
    }
    last = i;
  }
  for (var j = last! + 1; j < out.length; j++) {
    out[j] = out[last];
  }
}
