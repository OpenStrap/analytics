// Measurement tool, not a test: the synthetic corpora behind the low-heart-rate
// RSA respiratory-rate change. Seeded, no I/O except print. Run it on main and
// on the branch and diff the output:
//
//   cp tool/rsa_alias_corpus.dart tool/rsa_alias_corpus_run.dart   # untracked copy
//   dart run tool/rsa_alias_corpus_run.dart > /tmp/rsa_branch.txt
//   git switch main   # this file is new here, the untracked copy stays
//   dart run tool/rsa_alias_corpus_run.dart > /tmp/rsa_main.txt
//   diff /tmp/rsa_main.txt /tmp/rsa_branch.txt
//
// It only calls `correctRr` and `rsaRespRate`, so it runs on both revisions.
// One line per night: corpus, parameters, the night's median true rate, then
// the published rate or ABSENT and, when published and off by more than
// 2 br/min, WRONG. A summary per corpus closes the output.
//
// flat    : constant heart rate 36–75 bpm × true 8–30 br/min, rate wandering
//           ±1 br/min, RSA amplitude falling with rate (Hirsch & Bishop 1981),
//           LF wave, beat noise; 90 min, 4 seeds (784 nights)
// drift   : 3 h, heart rate drifting ±3 bpm with +6 bpm REM surges, HR 40–55 ×
//           true 8–30, breathing independent of HR or rising 0.3 br/min per
//           bpm, 2 seeds (392 nights). The slow-heart-half check was found on
//           this corpus.
// heldout : a different night model written after the design was settled —
//           6 h, slower drift, a deep-sleep dip, +8 bpm REM, breathing/HR
//           coupling −0.1/0.15/0.4, irregular breathing, HR 37–52 × true
//           9–29, unseen seeds (504 nights)
// nobreath: the drift model with no RSA, HR 40–55, 4 seeds (16 nights) — must
//           publish nothing
//
// "In claim" below means a true rate under 29.5 br/min: the module states it
// cannot see a true rate at or above 30 (`respHiHz`).
import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';

typedef Night = ({List<double> nn, List<double> t, double trueMed});

double _median(List<double> v) => (v..sort())[v.length ~/ 2];

Night flatNight(int hr, int br, int seed) {
  final r = math.Random(hr * 1000 + br * 10 + seed);
  final meanRr = 60000.0 / hr;
  final nn = <double>[], t = <double>[], brs = <double>[];
  var clock = 0.0, phase = r.nextDouble() * 6.28, prevS = 0.0;
  while (clock < 90 * 60 * 1000) {
    final s = clock / 1000;
    final b = br + 1.0 * math.sin(2 * math.pi * s / 1200 + seed);
    brs.add(b);
    phase += 2 * math.pi * (b / 60) * (s - prevS);
    prevS = s;
    final v = meanRr +
        (50 * 12 / br) * math.sin(phase) +
        20 * math.sin(2 * math.pi * 0.08 * s + seed) +
        (r.nextDouble() - .5) * 16;
    clock += v;
    nn.add(v);
    t.add(clock);
  }
  return (nn: nn, t: t, trueMed: _median(brs));
}

Night driftNight(double hr0, double br0, double k, int seed,
    {bool rsa = true}) {
  final r =
      math.Random(seed * 7919 + (hr0 * 100).round() + (br0 * 10).round());
  final phi = r.nextDouble() * 6.28;
  final nn = <double>[], t = <double>[], brs = <double>[];
  var clock = 0.0, phase = 0.0, prev = 0.0;
  while (clock < 3 * 3600 * 1000) {
    final s = clock / 1000;
    final rem = (s % 5400) > 3600 && (s % 5400) < 4800 ? 6.0 : 0.0;
    final hr = hr0 + 3 * math.sin(2 * math.pi * s / 5400 + phi) + rem;
    final br =
        br0 + k * (hr - hr0) + 0.7 * math.sin(2 * math.pi * s / 1300 + phi);
    brs.add(br);
    phase += 2 * math.pi * (br / 60) * (s - prev);
    prev = s;
    final v = 60000 / hr +
        (rsa ? (600 / br) * math.sin(phase) : 0) +
        20 * math.sin(2 * math.pi * 0.08 * s + phi) +
        (r.nextDouble() - .5) * 16;
    clock += v;
    nn.add(v);
    t.add(clock);
  }
  return (nn: nn, t: t, trueMed: _median(brs));
}

Night heldOutNight(double hr0, double br0, double k, int seed) {
  final r = math.Random(seed * 104729 +
      (hr0 * 1000).round() +
      (br0 * 37).round() +
      (k * 1e4).round());
  final phi = r.nextDouble() * 6.28;
  final nn = <double>[], t = <double>[], brs = <double>[];
  var clock = 0.0, phase = 0.0, prev = 0.0, brNoise = 0.0;
  while (clock < 6 * 3600 * 1000) {
    final s = clock / 1000;
    final cyc = s % 5400;
    final rem = (cyc > 4200 && cyc < 5300 && s > 5400) ? 8.0 : 0.0;
    final deep = (cyc > 1200 && cyc < 2800) ? -2.5 : 0.0;
    final hr = hr0 + 2 * math.sin(2 * math.pi * s / 9000 + phi) + rem + deep;
    brNoise = 0.995 * brNoise + 0.08 * (r.nextDouble() - .5);
    final br = math.max(6.0, br0 + k * (hr - hr0) + brNoise * 6);
    brs.add(br);
    phase += 2 * math.pi * (br / 60) * (s - prev);
    prev = s;
    final amp = (700 / br) * (0.7 + 0.3 * math.sin(2 * math.pi * s / 2000));
    final v = 60000 / hr +
        amp * math.sin(phase) +
        25 * math.sin(2 * math.pi * 0.07 * s + phi) +
        (r.nextDouble() - .5) * 20;
    clock += v;
    nn.add(v);
    t.add(clock);
  }
  return (nn: nn, t: t, trueMed: _median(brs));
}

class _Tally {
  int nights = 0, published = 0, wrong = 0, wrongInClaim = 0;
  int normal = 0, normalPublished = 0;
}

final _tallies = <String, _Tally>{};

void run(String corpus, String params, Night x) {
  final c = correctRr(x.nn, rrTsMs: x.t);
  final m =
      rsaRespRate(c.nn, c.nnTimesMs, artifactFraction: 1 - c.cleanFraction);
  final t = _tallies.putIfAbsent(corpus, _Tally.new);
  t.nights++;
  final normal = x.trueMed >= 12 && x.trueMed <= 20;
  if (normal) t.normal++;
  var out = 'ABSENT';
  if (m.present) {
    t.published++;
    if (normal) t.normalPublished++;
    out = m.value!.brpm!.toStringAsFixed(2);
    if ((m.value!.brpm! - x.trueMed).abs() > 2) {
      t.wrong++;
      if (x.trueMed < 29.5) t.wrongInClaim++;
      out += ' WRONG';
    }
  }
  print('$corpus $params true ${x.trueMed.toStringAsFixed(2)} -> $out');
}

void main() {
  for (final hr in [36, 40, 42, 44, 45, 46, 48, 50, 52, 55, 58, 60, 65, 75]) {
    for (final br in [8, 10, 12, 13, 14, 15, 16, 18, 20, 22, 24, 26, 28, 30]) {
      for (var seed = 0; seed < 4; seed++) {
        run('flat', 'hr $hr br $br seed $seed', flatNight(hr, br, seed));
      }
    }
  }
  for (final hr in [40.0, 42.0, 44.0, 46.0, 48.0, 50.0, 55.0]) {
    for (final br in [8.0, 10.0, 12.0, 13.0, 14.0, 15.0, 16.0, 18.0, 20.0,
        22.0, 24.0, 26.0, 28.0, 30.0]) {
      for (final k in [0.0, 0.3]) {
        for (var seed = 0; seed < 2; seed++) {
          run('drift', 'hr $hr br $br k $k seed $seed',
              driftNight(hr, br, k, seed));
        }
      }
    }
  }
  for (final hr in [37.0, 39.0, 41.0, 43.0, 45.0, 47.0, 52.0]) {
    for (final br in [9.0, 11.0, 13.0, 14.0, 15.0, 17.0, 19.0, 21.0, 23.0,
        25.0, 27.0, 29.0]) {
      for (final k in [-0.1, 0.15, 0.4]) {
        for (var seed = 10; seed < 12; seed++) {
          run('heldout', 'hr $hr br $br k $k seed $seed',
              heldOutNight(hr, br, k, seed));
        }
      }
    }
  }
  for (final hr in [40.0, 44.0, 48.0, 55.0]) {
    for (var seed = 0; seed < 4; seed++) {
      run('nobreath', 'hr $hr seed $seed',
          driftNight(hr, 14, 0, seed, rsa: false));
    }
  }
  print('');
  _tallies.forEach((corpus, t) => print('SUMMARY $corpus: nights ${t.nights}, '
      'published ${t.published}, normal 12–20 br/min published '
      '${t.normalPublished}/${t.normal}, wrong (> 2 br/min) ${t.wrong}, '
      'of them in claim (true < 29.5) ${t.wrongInClaim}'));
}
