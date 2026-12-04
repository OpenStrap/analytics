// Measurement tool: hrvFreq (and so lombScargle) on whole synthetic nights.
// Not a test; no lib/ changes. Seeded, no I/O except print. Run it on main and
// on the branch: the band powers must agree, the times are the point.
//
//   dart compile exe tool/bench_lomb_scargle.dart -o /tmp/bench_ls
//   /tmp/bench_ls            (or: dart run tool/bench_lomb_scargle.dart)
//
// Nights of 18k, 22k and 24k beats (a sleep window at 43–47 bpm), breathing at
// ~14/min, slow wander and jitter, 3 % of beats dropped. Each night: one warm-up,
// then the mean of 3 timed runs.
import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';

double _gauss(math.Random r) =>
    math.sqrt(-2 * math.log(r.nextDouble() + 1e-12)) *
    math.cos(2 * math.pi * r.nextDouble());

({List<double> nn, List<double> ts}) _night(int beats, int seed) {
  final r = math.Random(seed);
  final nn = <double>[], ts = <double>[];
  var t = 1796100000000.0, phase = 0.0, lf = 0.0;
  const meanRr = 1330.0;
  for (var i = 0; nn.length < beats; i++) {
    phase += 2 * math.pi * (14 / 60) * (meanRr / 1000);
    lf = lf * 0.97 + _gauss(r) * 8;
    final v = meanRr + 100 * math.sin(phase) + lf + _gauss(r) * 5;
    t += v;
    if (r.nextDouble() >= 0.03) {
      nn.add(v);
      ts.add(t);
    }
  }
  return (nn: nn, ts: ts);
}

void main() {
  for (final (beats, seed) in [(18000, 1), (22000, 2), (24000, 3)]) {
    final n = _night(beats, seed);
    Metric<HrvFreq> run() => hrvFreq(n.nn, n.ts, artifactFraction: 0.05);
    final warm = run();
    final sw = Stopwatch()..start();
    for (var i = 0; i < 3; i++) {
      run();
    }
    final ms = sw.elapsedMicroseconds / 3 / 1000;
    final v = warm.value;
    String f(double? x) => x == null ? 'null' : x.toStringAsPrecision(10);
    print('beats=$beats hrvFreq=${ms.toStringAsFixed(0)} ms  '
        'lf=${f(v?.lf)} hf=${f(v?.hf)} vlf=${f(v?.vlf)} lfhf=${f(v?.lfhf)}');
  }
}
