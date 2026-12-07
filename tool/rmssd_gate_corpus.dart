// Measurement tool, not a test: the synthetic corpora behind the low-HR RMSSD
// gate change. Seeded, no I/O except print. Run it on main and on the branch
// and diff the output:
//
//   cp tool/rmssd_gate_corpus.dart tool/rmssd_gate_corpus_run.dart   # untracked copy
//   dart run tool/rmssd_gate_corpus_run.dart > /tmp/gate_branch.txt
//   git switch main   # this file is new here, the untracked copy stays
//   dart run tool/rmssd_gate_corpus_run.dart > /tmp/gate_main.txt
//   diff /tmp/gate_main.txt /tmp/gate_branch.txt
//
// One line per night: corpus, parameters, then the sleep-session headline
// (`sleepSessionWindowedRmssd`) and `nocturnalRmssd` (on `correctRr` output),
// each as a value in ms or ABSENT. A summary per corpus closes the output.
//
// typical : HR 55/60/65/75, RSA 25/50 ms, 0/5 % dropped beats, no / 1+1 % /
//           3+2 % ectopic pairs + missed beats, 3 seeds (144 nights)
// noise   : white RR jitter 20/60 ms with no breathing or slow wander, HR
//           42/55/75, the same dropout and artifact grid, 3 seeds (108 nights)
// lowhr   : HR 42/46, 14/15 breaths/min, RSA 130 ms, 1/2/3 % dropped, 4 seeds
// misplaced: HR 44/46, 14 breaths/min, RSA 110 ms, 4/8 % of beats detected
//           15–28 % early or late, 1/3 % dropped, 4 seeds
//
// Clean synthetic beats rarely trip the strict 20 % ectopic filter, which is
// what fragmented the real WHOOP 4 nights this was found on; `misplaced`
// imitates that, `lowhr` does not.
import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';

double _gauss(math.Random r) =>
    math.sqrt(-2 * math.log(r.nextDouble() + 1e-12)) *
    math.cos(2 * math.pi * r.nextDouble());

const gateStartSec = 1796100000;
const gateDurSec = 7 * 3600;

({List<double> rr, List<double> ts}) gateNight({
  required double hr,
  required int seed,
  double breathsPerMin = 14,
  double rsaMs = 0,
  double noiseMs = 5,
  bool lfWander = true,
  double drop = 0,
  double ectopic = 0,
  double missed = 0,
  double misplaced = 0,
}) {
  final r = math.Random(seed);
  final rr = <double>[], ts = <double>[];
  final meanRr = 60000 / hr;
  var t = gateStartSec * 1000.0, phase = 0.0, br = breathsPerMin, amp = rsaMs;
  var lf = 0.0;
  double? pending;
  var carry = 0.0;
  while (t < (gateStartSec + gateDurSec) * 1000.0) {
    final p0 = phase;
    phase += 2 * math.pi * (br / 60) * (meanRr / 1000);
    if ((phase / (2 * math.pi)).floor() != (p0 / (2 * math.pi)).floor()) {
      br = (breathsPerMin + _gauss(r) * 2).clamp(6, 24).toDouble();
      amp = rsaMs * (1 + _gauss(r) * .25);
    }
    if (lfWander) lf = lf * 0.97 + _gauss(r) * 8;
    var v = meanRr + amp * math.sin(phase) + lf + _gauss(r) * noiseMs;
    if (pending != null) {
      v += pending;
      pending = null;
    }
    // A beat detected 15–28 % of the interval early or late; the next
    // interval absorbs the shift, as optical beat detection does.
    v -= carry;
    carry = 0;
    if (misplaced > 0 && r.nextDouble() < misplaced) {
      carry = (0.15 + 0.13 * r.nextDouble()) * v * (r.nextBool() ? 1 : -1);
      v += carry;
    }
    final u = r.nextDouble();
    final beats = <double>[];
    if (u < ectopic) {
      beats.addAll([v * 0.7, v * 1.3]);
    } else if (u < ectopic + missed) {
      pending = v;
      continue;
    } else {
      beats.add(v);
    }
    for (final b in beats) {
      t += b;
      if (r.nextDouble() >= drop) {
        rr.add(b);
        ts.add(t);
      }
    }
  }
  return (rr: rr, ts: ts);
}

String _fmt(Metric<double> m) =>
    m.present ? m.value!.toStringAsFixed(1) : 'ABSENT';

void main() {
  final summary = <String, List<int>>{}; // corpus -> [nights, session, nocturnal]
  void night(String corpus, String label, ({List<double> rr, List<double> ts}) n) {
    final s = sleepSessionWindowedRmssd(n.rr, n.ts,
        startSec: gateStartSec, endSec: gateStartSec + gateDurSec);
    final c = correctRr(n.rr, rrTsMs: n.ts);
    final t0 = n.ts.first;
    final noc = nocturnalRmssd(c.nn, [for (final t in c.nnTimesMs) t + t0]);
    print('$corpus $label session=${_fmt(s)} nocturnal=${_fmt(noc)}');
    final tally = summary.putIfAbsent(corpus, () => [0, 0, 0]);
    tally[0]++;
    if (s.present) tally[1]++;
    if (noc.present) tally[2]++;
  }

  const artifacts = [(0.0, 0.0), (0.01, 0.01), (0.03, 0.02)];
  for (final hr in [55.0, 60.0, 65.0, 75.0]) {
    for (final rsa in [25.0, 50.0]) {
      for (final drop in [0.0, 0.05]) {
        for (final (ect, miss) in artifacts) {
          for (var seed = 0; seed < 3; seed++) {
            night('typical',
                'hr=$hr rsa=$rsa drop=$drop ect=$ect miss=$miss seed=$seed',
                gateNight(hr: hr, seed: seed, rsaMs: rsa, drop: drop,
                    ectopic: ect, missed: miss));
          }
        }
      }
    }
  }
  for (final hr in [42.0, 55.0, 75.0]) {
    for (final noise in [20.0, 60.0]) {
      for (final drop in [0.0, 0.05]) {
        for (final (ect, miss) in artifacts) {
          for (var seed = 0; seed < 3; seed++) {
            night('noise',
                'hr=$hr white=$noise drop=$drop ect=$ect miss=$miss seed=$seed',
                gateNight(hr: hr, seed: seed, noiseMs: noise, lfWander: false,
                    drop: drop, ectopic: ect, missed: miss));
          }
        }
      }
    }
  }
  for (final hr in [42.0, 46.0]) {
    for (final br in [14.0, 15.0]) {
      for (final drop in [0.01, 0.02, 0.03]) {
        for (var seed = 0; seed < 4; seed++) {
          night('lowhr', 'hr=$hr br=$br drop=$drop seed=$seed',
              gateNight(hr: hr, seed: seed, breathsPerMin: br, rsaMs: 130,
                  drop: drop));
        }
      }
    }
  }
  for (final hr in [44.0, 46.0]) {
    for (final p in [0.04, 0.08]) {
      for (final drop in [0.01, 0.03]) {
        for (var seed = 0; seed < 4; seed++) {
          night('misplaced', 'hr=$hr misplaced=$p drop=$drop seed=$seed',
              gateNight(hr: hr, seed: seed, rsaMs: 110, drop: drop,
                  misplaced: p));
        }
      }
    }
  }
  summary.forEach((corpus, t) => print(
      '# $corpus: ${t[0]} nights, session published ${t[1]}, nocturnal published ${t[2]}'));
}
