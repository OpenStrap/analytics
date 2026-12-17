// RESPIRATION & SpO₂ family tests.
//
// (1) Synthetic KNOWN-ANSWER: this family is NET-NEW with no TS oracle, so we
//     drive each method with a signal whose answer we constructed and assert it
//     recovers it.
// (2) PLAUSIBILITY on the real ../whoop_hist.jsonl capture (HR/RR + green/red/
//     IR ADC via parseR24): outputs are physiologically sane and nothing
//     crashes. The capture is a short (~9 min) snippet, so apnea/ODI are
//     synthetic-validated; on real data we only assert sanity + no-crash.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:test/test.dart';
import 'package:openstrap_analytics/onehz.dart';
import 'package:openstrap_protocol/openstrap_protocol.dart';

// ---------------------------------------------------------------------------
// Synthetic signal builders.
// ---------------------------------------------------------------------------

/// Build an RR (NN) series whose RR is sinusoidally modulated at [modHz]
/// (respiratory sinus arrhythmia). Mean HR [hrBpm], modulation depth [ampMs].
/// Returns (rrMs, beatTimesMs). RR sampled at the beats themselves (the times
/// are the cumulative NN, exactly how the band reports beat-to-beat RR).
({List<double> rr, List<double> times}) syntheticRsaRr({
  required double modHz,
  double hrBpm = 60,
  double ampMs = 40,
  int beats = 400,
}) {
  final meanRr = 60000.0 / hrBpm;
  final rr = <double>[];
  final times = <double>[];
  var t = 0.0; // ms
  for (var i = 0; i < beats; i++) {
    // Phase advances with elapsed time so the modulation is in real-time Hz.
    final phase = 2 * math.pi * modHz * (t / 1000.0);
    final r = meanRr + ampMs * math.sin(phase);
    t += r;
    rr.add(r);
    times.add(t);
  }
  return (rr: rr, times: times);
}

/// Build a 1 Hz ADC sinusoid at [hz] over [seconds] with a DC offset + slow
/// drift, the RIIV target.
({List<double> adc, List<double> ts}) syntheticRiivAdc({
  required double hz,
  int seconds = 120,
  double dc = 10000,
  double amp = 200,
}) {
  final adc = <double>[];
  final ts = <double>[];
  for (var s = 0; s < seconds; s++) {
    final drift = 0.5 * s; // slow baseline wander
    adc.add(dc + drift + amp * math.sin(2 * math.pi * hz * s));
    ts.add(s.toDouble());
  }
  return (adc: adc, ts: ts);
}

/// [hours] of RSA at [hrBpm], breathing drifting [resp0Brpm] → [resp1Brpm] on
/// a random-walk baseline. Beats inside [dropouts] (hours) happen but are NOT
/// recorded — the heart kept beating, the sensor did not see it.
({List<double> rr, List<double> t}) gappyRsaNight(
  int seed, {
  double hrBpm = 55,
  double hours = 7,
  double resp0Brpm = 16,
  double resp1Brpm = 14,
  List<(double, double)> dropouts = const [],
}) {
  final rnd = math.Random(seed);
  final rr = <double>[], t = <double>[];
  final base = 60000.0 / hrBpm, totalSec = hours * 3600;
  final f0 = resp0Brpm / 60, f1 = resp1Brpm / 60;
  var tMs = 0.0, walk = 0.0;
  while (tMs < totalSec * 1000) {
    final sec = tMs / 1000;
    final phase =
        2 * math.pi * (f0 * sec + (f1 - f0) * sec * sec / (2 * totalSec));
    walk = (walk + (rnd.nextDouble() - 0.5) * 12) * 0.98;
    final v = base + walk + 40 * math.sin(phase);
    tMs += v;
    final h = sec / 3600;
    if (dropouts.any((d) => h >= d.$1 && h < d.$2)) continue;
    rr.add(v);
    t.add(tMs);
  }
  return (rr: rr, t: t);
}

void main() {
  _resp01Tests();
  // -------------------------------------------------------------------------
  // 1. SYNTHETIC KNOWN-ANSWER
  // -------------------------------------------------------------------------
  group('synthetic known-answer', () {
    test('RSA: RR modulated at 0.25 Hz -> ~15 br/min', () {
      final s = syntheticRsaRr(modHz: 0.25, hrBpm: 60, ampMs: 40, beats: 500);
      final corr = correctRr(s.rr);
      final m = rsaRespRate(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      expect(m.present, isTrue, reason: m.note);
      final brpm = m.value!.brpm!;
      // 0.25 Hz = 15 br/min.
      expect(brpm, closeTo(15, 1.5), reason: 'got $brpm br/min');
      expect(m.tier, Tier.high);
      expect(m.confidence, greaterThan(0));
    });

    test('RSA: a different rate (0.20 Hz -> ~12 br/min) also recovered', () {
      final s = syntheticRsaRr(modHz: 0.20, hrBpm: 65, ampMs: 35, beats: 500);
      final corr = correctRr(s.rr);
      final m = rsaRespRate(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      expect(m.present, isTrue, reason: m.note);
      expect(m.value!.brpm!, closeTo(12, 1.5));
    });

    test('RSA: 26.4 br/min is REPORTED, not folded to a plausible 22', () {
      // an-motion-1. The search band stopped at rsaHiHz (0.40 Hz = 24 br/min)
      // while the anti-alias guard tested respHiHz (0.5), so the guard was dead
      // code and any real rate above 24 br/min came back as the largest
      // SPURIOUS in-band peak at confidence 0.90. Measured pre-fix:
      // 26.4 -> 22.23, 28.8 -> 17.43, both present. The search now runs to the
      // window's own beat-rate Nyquist.
      for (final trueBrpm in [26.4, 28.8]) {
        final s = syntheticRsaRr(
            modHz: trueBrpm / 60.0, hrBpm: 75, ampMs: 40, beats: 600);
        final corr = correctRr(s.rr);
        final m = rsaRespRate(corr.nn, corr.nnTimesMs,
            artifactFraction: 1 - corr.cleanFraction);
        expect(m.present, isTrue, reason: m.note);
        expect(m.value!.brpm!, closeTo(trueBrpm, 1.5),
            reason: 'got ${m.value!.brpm} for a true $trueBrpm br/min');
      }
    });

    test('RSA: a rate the BEAT RATE cannot resolve is ABSENT, not a number',
        () {
      // The tachogram is sampled once per beat, so at HR 43 (NN ~1400 ms) the
      // Nyquist is ~21 br/min — below the HF band itself. A 26 br/min breather
      // folds to a full-height peak at 16.9 br/min that no spectral test can
      // tell from a genuine 16.9. The honest output is nothing.
      final s =
          syntheticRsaRr(modHz: 26 / 60.0, hrBpm: 43, ampMs: 40, beats: 600);
      final corr = correctRr(s.rr);
      final m = rsaRespRate(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
      expect(m.confidence, 0);
      expect(m.note, contains('alias'));
    });

    // LOW SLEEPING HR. The gate used to withhold the WHOLE night whenever the
    // beat Nyquist fell under 24 br/min — every sleeper under ~48 bpm, however
    // slowly they breathed (reported: "sleeping heart rate 44.876589 bpm …
    // rate withheld"). Aliasing is a mirror about the Nyquist: a peak is only
    // ambiguous when its mirror is itself a breathing rate (≤ 30 br/min).
    group('RSA at a low sleeping heart rate (45 bpm, Nyquist 22.5 br/min)', () {
      Metric<RespEstimate> at(double brpm, {double hr = 45}) {
        final s = syntheticRsaRr(
            modHz: brpm / 60.0, hrBpm: hr, ampMs: 40, beats: 1500);
        final c = correctRr(s.rr);
        return rsaRespRate(c.nn, c.nnTimesMs,
            artifactFraction: 1 - c.cleanFraction);
      }

      test('the unambiguous limit is 1/NN − 30 br/min, capped', () {
        expect(rsaUnambiguousHz(60 / 45) * 60, closeTo(15.0, 1e-9));
        expect(rsaUnambiguousHz(1.0), respHiHz); // HR 60: whole band
        expect(rsaUnambiguousHz(0.8), respHiHz);
      });

      test('a slow breather (12 and 14 br/min) is REPORTED', () {
        for (final brpm in [12.0, 14.0]) {
          final m = at(brpm);
          expect(m.present, isTrue, reason: '$brpm: ${m.note}');
          expect(m.value!.brpm!, closeTo(brpm, 1.0));
          expect(m.note, contains('free of aliasing below 15.0 br/min'));
        }
      });

      test('a peak that could be a fold (18 br/min ↔ 27) is withheld', () {
        final m = at(18);
        expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
        expect(m.note, contains('alias'));
        final hr = RegExp(r'heart rate ([0-9.]+) bpm').firstMatch(m.note!);
        expect(double.parse(hr!.group(1)!), closeTo(45, 1.0));
      });

      test('a fast breather folded into the band (26 → ~19) is withheld', () {
        final m = at(26);
        expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
        expect(m.note, contains('alias'));
      });

      test('the stream agrees with the batch', () {
        final s = syntheticRsaRr(
            modHz: 13 / 60.0, hrBpm: 45, ampMs: 40, beats: 1500);
        final c = correctRr(s.rr);
        final batch = rsaRespRate(c.nn, c.nnTimesMs,
            artifactFraction: 1 - c.cleanFraction);
        final stream = RsaRespStream()..fold(c.nn, c.nnTimesMs);
        final snap = stream.snapshot(artifactFraction: 1 - c.cleanFraction);
        expect(batch.present, isTrue, reason: batch.note);
        expect(snap.value!.brpm, batch.value!.brpm);
        expect(snap.confidence, batch.confidence);
        expect(snap.note, batch.note);
      });

      // The evidence sweep, pinned: a realistic night (rate wandering ±1
      // br/min, RSA amplitude falling with rate — Hirsch & Bishop 1981 — an LF
      // wave and beat noise) at sleeping HR 42–58 × true 8–28 br/min. Whatever
      // is published must be the true rate; the old gate published 26 and 28
      // as 20–24 at confidence 0.9 here.
      test('sweep: nothing published at HR 42–58 is an alias', () {
        var published = 0;
        for (final hr in [42, 45, 48, 50, 55, 58]) {
          for (final br in [8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28]) {
            final r = math.Random(hr * 100 + br);
            final meanRr = 60000.0 / hr;
            final nn = <double>[], t = <double>[];
            var clock = 0.0, phase = 0.0, prev = 0.0;
            while (clock < 60 * 60 * 1000) {
              final sec = clock / 1000;
              final f = (br + math.sin(2 * math.pi * sec / 1200)) / 60;
              phase += 2 * math.pi * f * (sec - prev);
              prev = sec;
              final v = meanRr +
                  (600 / br) * math.sin(phase) +
                  20 * math.sin(2 * math.pi * 0.08 * sec) +
                  (r.nextDouble() - .5) * 16;
              clock += v;
              nn.add(v);
              t.add(clock);
            }
            final c = correctRr(nn, rrTsMs: t);
            final m = rsaRespRate(c.nn, c.nnTimesMs,
                artifactFraction: 1 - c.cleanFraction);
            if (!m.present) continue;
            published++;
            expect(m.value!.brpm!, closeTo(br.toDouble(), 2.0),
                reason: 'HR $hr, true $br br/min published as '
                    '${m.value!.brpm} — an alias');
          }
        }
        expect(published, greaterThan(30), reason: 'the sweep must publish');
      });

      // HEART-RATE TRACKING. A night whose heart rate drifts (deep sleep,
      // REM surges) tells a past-limit peak from an alias: the alias sits at
      // HR − f_true and moves 1 br/min per bpm, breathing does not.
      ({List<double> nn, List<double> t}) driftNight(
          double hr0, double brpm, {double hrSwing = 3, int seed = 1}) {
        final r = math.Random(seed);
        final nn = <double>[], t = <double>[];
        var clock = 0.0, phase = 0.0, prev = 0.0;
        while (clock < 3 * 3600 * 1000) {
          final sec = clock / 1000;
          final rem = (sec % 5400) > 3600 && (sec % 5400) < 4800 ? 6.0 : 0.0;
          final hr = hr0 + hrSwing * math.sin(2 * math.pi * sec / 5400) + rem;
          phase += 2 * math.pi * (brpm / 60) * (sec - prev);
          prev = sec;
          final v = 60000 / hr +
              (600 / brpm) * math.sin(phase) +
              20 * math.sin(2 * math.pi * 0.08 * sec) +
              (r.nextDouble() - .5) * 16;
          clock += v;
          nn.add(v);
          t.add(clock);
        }
        return (nn: nn, t: t);
      }

      Metric<RespEstimate> rate(({List<double> nn, List<double> t}) x) {
        final c = correctRr(x.nn, rrTsMs: x.t);
        return rsaRespRate(c.nn, c.nnTimesMs,
            artifactFraction: 1 - c.cleanFraction);
      }

      test('rsaHrTrackingSlope: an alias moves 1 br/min per bpm', () {
        final hr = [for (var i = 0; i < 40; i++) 38.0 + i * 0.25];
        final alias = [for (final h in hr) h - 27];
        final fit = rsaHrTrackingSlope(hr, alias)!;
        expect(fit.slope, closeTo(1, 1e-9));
        expect(rsaHrTrackingTest(hr, alias)!.pass, isFalse);
        final flat = [for (var i = 0; i < 40; i++) 14.0 + (i.isEven ? .2 : -.2)];
        expect(rsaHrTrackingTest(hr, flat)!.pass, isTrue);
        expect(rsaHrTrackingSlope(hr.sublist(0, 9), flat.sublist(0, 9)), isNull,
            reason: 'under 10 sub-windows');
        expect(rsaHrTrackingSlope(List.filled(20, 44.0), flat.sublist(0, 20)),
            isNull, reason: 'heart rate never moved');
      });

      test('a 14 br/min breather on the limit, heart rate drifting: REPORTED',
          () {
        final m = rate(driftNight(43, 14));
        expect(m.present, isTrue, reason: m.note);
        expect(m.value!.brpm!, closeTo(14, 1.0));
        expect(m.note, contains('did not follow heart rate'));
      });

      test('a full alias (true 27 at HR ~43) is withheld despite the drift', () {
        final m = rate(driftNight(43, 27));
        expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
        expect(m.note, contains('alias'));
      });

      // Nights from the evidence sweeps that the POOLED slope alone published
      // wrong (verified by disabling the slow-heart-half fit): the sweeps'
      // own generators, reproduced exactly.
      ({List<double> nn, List<double> t}) designNight(
          double hr0, double br0, int seed) {
        final r = math.Random(
            seed * 7919 + (hr0 * 100).round() + (br0 * 10).round());
        final phi = r.nextDouble() * 6.28;
        final nn = <double>[], t = <double>[];
        var clock = 0.0, phase = 0.0, prev = 0.0;
        while (clock < 3 * 3600 * 1000) {
          final sec = clock / 1000;
          final rem = (sec % 5400) > 3600 && (sec % 5400) < 4800 ? 6.0 : 0.0;
          final hr = hr0 + 3 * math.sin(2 * math.pi * sec / 5400 + phi) + rem;
          final br = br0 + 0.7 * math.sin(2 * math.pi * sec / 1300 + phi);
          phase += 2 * math.pi * (br / 60) * (sec - prev);
          prev = sec;
          final v = 60000 / hr +
              (600 / br) * math.sin(phase) +
              20 * math.sin(2 * math.pi * 0.08 * sec + phi) +
              (r.nextDouble() - .5) * 16;
          clock += v;
          nn.add(v);
          t.add(clock);
        }
        return (nn: nn, t: t);
      }

      ({List<double> nn, List<double> t}) heldOutNight(
          double hr0, double br0, double k, int seed) {
        final r = math.Random(seed * 104729 +
            (hr0 * 1000).round() +
            (br0 * 37).round() +
            (k * 1e4).round());
        final phi = r.nextDouble() * 6.28;
        final nn = <double>[], t = <double>[];
        var clock = 0.0, phase = 0.0, prev = 0.0, brNoise = 0.0;
        while (clock < 6 * 3600 * 1000) {
          final sec = clock / 1000;
          final cyc = sec % 5400;
          final rem = (cyc > 4200 && cyc < 5300 && sec > 5400) ? 8.0 : 0.0;
          final deep = (cyc > 1200 && cyc < 2800) ? -2.5 : 0.0;
          final hr =
              hr0 + 2 * math.sin(2 * math.pi * sec / 9000 + phi) + rem + deep;
          brNoise = 0.995 * brNoise + 0.08 * (r.nextDouble() - .5);
          final br = math.max(6.0, br0 + k * (hr - hr0) + brNoise * 6);
          phase += 2 * math.pi * (br / 60) * (sec - prev);
          prev = sec;
          final amp = (700 / br) * (0.7 + 0.3 * math.sin(2 * math.pi * sec / 2000));
          final v = 60000 / hr +
              amp * math.sin(phase) +
              25 * math.sin(2 * math.pi * 0.07 * sec + phi) +
              (r.nextDouble() - .5) * 20;
          clock += v;
          nn.add(v);
          t.add(clock);
        }
        return (nn: nn, t: t);
      }

      test('a mixture (true 22 folds only in the slow-heart windows) is '
          'withheld', () {
        // At HR 37–49 a true 22 br/min is past the Nyquist in the slow-heart
        // sub-windows (fold HR − 22, slope 1) and resolved in the fast ones
        // (slope 0). Pooled the slope read 0.41 ± 0.03 and 19.5 br/min was
        // published; the slow-heart half shows the fold.
        final m = rate(designNight(40, 22, 0));
        expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
      });

      test('held-out: true ~27 at HR ~52 is not published as ~24.5', () {
        for (final k in [-0.1, 0.15]) {
          final m = rate(heldOutNight(52, 27, k, 10));
          if (m.present) {
            expect(m.value!.brpm!, closeTo(27, 2.0),
                reason: 'k $k: published ${m.value!.brpm}');
          }
        }
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('no heart-rate movement: the test cannot decide, so withheld', () {
        // A flat heart rate moves an alias no more than breathing, so the
        // slope says nothing. Clean synthetic peaks have near-zero scatter;
        // the resolution floor keeps that from passing. True 27 folds to 16.
        for (final brpm in [14.5, 27.0]) {
          final s = syntheticRsaRr(
              modHz: brpm / 60, hrBpm: 43, ampMs: 40, beats: 3000);
          final c = correctRr(s.rr);
          final flat = rsaRespRate(c.nn, c.nnTimesMs,
              artifactFraction: 1 - c.cleanFraction);
          expect(flat.present, isFalse, reason: '$brpm: got ${flat.value?.brpm}');
          expect(flat.note, contains('alias'));
        }
        // REM surges alone: the slow-heart half of the night never moves, so
        // the half the fold would show in cannot be tested — withheld.
        final m = rate(driftNight(43, 14.5, hrSwing: 0));
        expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
        expect(m.note, contains('slow-heart half'));
      });

      // The drift sweep, pinned: heart rate drifting ±3 bpm with REM surges,
      // true 10–28 br/min at HR 40–46. Whatever is published is the true
      // rate — including the true 22 at HR 40 the pooled-only test got wrong.
      test('drift sweep: nothing published at HR 40–46 is an alias', () {
        var published = 0;
        for (final hr in [40.0, 43.0, 46.0]) {
          for (final br in [10.0, 13.0, 16.0, 19.0, 22.0, 25.0, 28.0]) {
            final m = rate(driftNight(hr, br, seed: 0));
            if (!m.present) continue;
            published++;
            expect(m.value!.brpm!, closeTo(br, 2.0),
                reason: 'HR $hr, true $br published as ${m.value!.brpm}');
          }
        }
        expect(published, greaterThanOrEqualTo(6),
            reason: 'the slow breathers must come through');
      });

      test('stream and batch agree on a kept-by-tracking night', () {
        final x = driftNight(43, 14);
        final c = correctRr(x.nn, rrTsMs: x.t);
        final batch = rsaRespRate(c.nn, c.nnTimesMs,
            artifactFraction: 1 - c.cleanFraction);
        var stream = RsaRespStream()
          ..fold(c.nn.sublist(0, 4000), c.nnTimesMs.sublist(0, 4000));
        stream = RsaRespStream.fromJson(
            jsonDecode(jsonEncode(stream.toJson())) as Map<String, dynamic>);
        stream.fold(c.nn.sublist(4000), c.nnTimesMs.sublist(4000));
        final snap = stream.snapshot(artifactFraction: 1 - c.cleanFraction);
        expect(batch.present, isTrue, reason: batch.note);
        expect(snap.value!.brpm, batch.value!.brpm);
        expect(snap.confidence, batch.confidence);
        expect(snap.note, batch.note);
      });

      test('under ~39 bpm nothing is unambiguous: withheld up front', () {
        final m = at(10, hr: 36);
        expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
        expect(m.note, startsWith('sleeping heart rate'));
        expect(m.note, contains('alias'));
      });
    });

    test('RSA: the note states the ceiling actually enforced', () {
      // It used to say "1 Hz Nyquist caps rate at 30 br/min" while enforcing 24.
      final s = syntheticRsaRr(modHz: 0.25, hrBpm: 60, ampMs: 40, beats: 500);
      final corr = correctRr(s.rr);
      final m = rsaRespRate(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      expect(m.note, contains('could resolve up to'));
    });

    // -----------------------------------------------------------------------
    // WHOLE-NIGHT PERIODOGRAM regression. The old robustness surrogate took ONE
    // periodogram over the whole input and re-sampled it on 300/450/700-point
    // grids. Over a night the periodogram's bins are ~30x finer than that grid
    // step, so the three grids read three near-independent NOISE samples of a
    // band that (measured on 14 real nights) holds ~2600 local maxima. It
    // withheld 17 of 30 of the owner's nights, and when it did publish, the
    // number was often not even the band's maximum — one real night published
    // 10.66 br/min where that night's own sub-windows agree on 16.97.
    //
    // Signal below: 8 h of RSA whose rate ramps 19 -> 16 br/min (the drift
    // measured across his real nights), on a random-walk RR baseline. The
    // time-median rate is 17.5 br/min.
    // -----------------------------------------------------------------------
    ({List<double> rr, List<double> t}) rsaNight(int seed, {double hours = 8}) {
      final rnd = math.Random(seed);
      final rr = <double>[], t = <double>[];
      final totalSec = hours * 3600;
      const f0 = 19.0 / 60, f1 = 16.0 / 60;
      var tMs = 0.0, walk = 0.0;
      while (tMs < totalSec * 1000) {
        final sec = tMs / 1000;
        // Phase is the INTEGRAL of the instantaneous frequency.
        final phase =
            2 * math.pi * (f0 * sec + (f1 - f0) * sec * sec / (2 * totalSec));
        walk = (walk + (rnd.nextDouble() - 0.5) * 12) * 0.98;
        final v = 1000.0 + walk + 40 * math.sin(phase);
        tMs += v;
        rr.add(v);
        t.add(tMs);
      }
      return (rr: rr, t: t);
    }

    test(
        'RSA: an 8-hour night resolves its time-median rate, not a noise spike',
        () {
      // Measured, same three noise seeds: OLD published 18.48 / 16.94 / 16.06 —
      // three different answers to the same signal, each passing its own
      // agreement gate. NEW: 17.52 / 17.52 / 17.49 against a truth of 17.5.
      for (final seed in [11, 12, 13]) {
        final s = rsaNight(seed);
        final corr = correctRr(s.rr, rrTsMs: s.t);
        final m = rsaRespRate(corr.nn, corr.nnTimesMs,
            artifactFraction: 1 - corr.cleanFraction);
        expect(m.present, isTrue, reason: m.note);
        expect(m.value!.brpm!, closeTo(17.5, 0.3),
            reason: 'seed $seed got ${m.value!.brpm}');
        expect(m.confidence, greaterThan(0.85), reason: m.note);
      }
    });

    test('RSA: a shuffled (no-RSA) surrogate night is WITHHELD', () {
      // The honesty half of the gate. Shuffling NN destroys the respiratory
      // modulation and keeps the sampling geometry; measured sub-window
      // consensus falls to ~20% (33-42 of ~190) against 100% for the real
      // signal, and 15-28% on the owner's 14 real nights shuffled.
      final s = rsaNight(11);
      final corr = correctRr(s.rr, rrTsMs: s.t);
      final shuffled = [...corr.nn]..shuffle(math.Random(3));
      final m = rsaRespRate(shuffled, corr.nnTimesMs, artifactFraction: 0);
      expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
      expect(m.confidence, 0);
      expect(m.note, contains('sub-windows'));
    });

    test('RSA: trimming the night barely moves the rate', () {
      // The failure that started this: the SAME real night replayed with a
      // 24-minute-longer sleep window was withheld once and published 17.56 the
      // other time. Here, dropping the last 10% of the night (whose true
      // time-median rises 17.5 -> 17.65) moves the estimate 17.52 -> 17.65,
      // while the old rule moved 18.48 -> 16.37.
      final s = rsaNight(11);
      final corr = correctRr(s.rr, rrTsMs: s.t);
      final full = rsaRespRate(corr.nn, corr.nnTimesMs, artifactFraction: 0);
      final k = (corr.nn.length * 0.9).floor();
      final trimmed = rsaRespRate(
          corr.nn.sublist(0, k), corr.nnTimesMs.sublist(0, k),
          artifactFraction: 0);
      expect(full.present && trimmed.present, isTrue);
      expect((full.value!.brpm! - trimmed.value!.brpm!).abs(), lessThan(0.5),
          reason: '${full.value!.brpm} vs ${trimmed.value!.brpm}');
    });

    // -----------------------------------------------------------------------
    // GAPS. The beat-rate Nyquist used to be read off span/(n−1). correctRr's
    // beat times are re-anchored across dropouts and advance across rejected
    // beats, so that is the beat interval DIVIDED BY COVERAGE: below 48/HR
    // coverage (87 % at 55 bpm, 80 % at 60) a perfectly resolvable night was
    // withheld whole as an "alias" at a heart rate it never had.
    // -----------------------------------------------------------------------
    test('RSA: a 75 %-covered night at 55 bpm is NOT withheld as an alias', () {
      for (final seed in [11, 12, 13]) {
        final full = gappyRsaNight(seed);
        final gap = gappyRsaNight(seed, dropouts: [(1.0, 1.85), (4.0, 4.9)]);
        final cf = correctRr(full.rr, rrTsMs: full.t);
        final cg = correctRr(gap.rr, rrTsMs: gap.t);
        // The fixture really exercises the old pre-check: span/(n−1) > 1.25 s.
        final spanSec = (cg.nnTimesMs.last - cg.nnTimesMs.first) / 1000;
        expect(spanSec / (cg.nn.length - 1), greaterThan(1.25));
        final mf = rsaRespRate(cf.nn, cf.nnTimesMs,
            artifactFraction: 1 - cf.cleanFraction);
        final mg = rsaRespRate(cg.nn, cg.nnTimesMs,
            artifactFraction: 1 - cg.cleanFraction);
        expect(mf.present, isTrue, reason: mf.note);
        expect(mg.present, isTrue, reason: 'seed $seed: ${mg.note}');
        expect(mg.value!.brpm!, closeTo(mf.value!.brpm!, 1.0));
        expect(mg.value!.brpm!, closeTo(15.0, 0.8)); // time-median of 16→14
        expect(mg.value!.usableSubwindows!, lessThan(mg.value!.subwindows!),
            reason: 'the holes cost sub-windows, and the value says so');
      }
    });

    test('RSA: the withheld note states the TRUE heart rate', () {
      final s = gappyRsaNight(5,
          hrBpm: 43,
          hours: 2,
          resp0Brpm: 20,
          resp1Brpm: 20,
          dropouts: [(0.5, 0.9)]);
      final c = correctRr(s.rr, rrTsMs: s.t);
      final m =
          rsaRespRate(c.nn, c.nnTimesMs, artifactFraction: 1 - c.cleanFraction);
      expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
      expect(m.note, contains('alias'));
      final hr = RegExp(r'heart rate ([0-9.]+) bpm').firstMatch(m.note!);
      expect(hr, isNotNull, reason: m.note);
      expect(double.parse(hr!.group(1)!), closeTo(43, 1.0),
          reason: 'the gap-blind ratio printed ~33 bpm');
    });

    test('RSA: 12 contiguous minutes publish only at low confidence (was 0.9)',
        () {
      // Three full 300 s sub-windows agree, so a rate is honestly resolvable;
      // what it is not is a confident NIGHT. Measured: 15.0 br/min at 0.9
      // before confidence scaled with usable sub-windows, 0.25 (3/12) now.
      final s = gappyRsaNight(7, dropouts: [(0.0, 3.4), (3.6, 7.0)]); // 12 min
      final c = correctRr(s.rr, rrTsMs: s.t);
      final m =
          rsaRespRate(c.nn, c.nnTimesMs, artifactFraction: 1 - c.cleanFraction);
      expect(m.present, isTrue, reason: m.note);
      expect(m.value!.brpm!, closeTo(15.0, 0.8));
      expect(m.value!.usableSubwindows, 3);
      expect(m.confidence, lessThanOrEqualTo(0.25));
    });

    test('RSA: 12 minutes scattered over an hour stay absent, and say why', () {
      // Four 3-minute bursts, one every 15 minutes: no 300 s sub-window holds
      // more than 60 % of its time in beats, most hold none. Unlike the next
      // test (beats everywhere, holes everywhere) this is a night with too
      // little signal in total, not a gappy one.
      final s = gappyRsaNight(7, hours: 1, dropouts: [
        for (var k = 0; k < 4; k++) (k * 0.25 + 0.05, k * 0.25 + 0.25)
      ]);
      // The fixture is what it says: four bursts of ~3 min, ~12 min of beats.
      final bursts = <List<double>>[
        [s.t.first, s.t.first]
      ];
      for (final x in s.t.skip(1)) {
        if (x - bursts.last[1] > 60e3) bursts.add([x, x]);
        bursts.last[1] = x;
      }
      expect(bursts, hasLength(4));
      for (final b in bursts) {
        expect((b[1] - b[0]) / 1000, inInclusiveRange(170, 185));
      }
      expect(s.rr.fold<double>(0, (a, v) => a + v) / 60e3, closeTo(12, 0.5));
      final c = correctRr(s.rr, rrTsMs: s.t);
      final m =
          rsaRespRate(c.nn, c.nnTimesMs, artifactFraction: 1 - c.cleanFraction);
      expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
      expect(m.confidence, 0);
      expect(m.note, contains('sub-windows'));
      // The empty stretches are gaps, and the note says so.
      expect(m.note, contains('covered by clean beats'));
      expect(m.note, isNot(contains('alias')));
    });

    test(
        'RSA: a sub-window full of holes is counted as gappy, not as a low '
        'beat rate', () {
      // 2 h at 55 bpm with a 100 s hole every 5 minutes: every 300 s
      // sub-window is ~67 % covered. The old code withheld it whole as an
      // alias at an apparent ~37 bpm.
      final s = gappyRsaNight(9, hours: 2, dropouts: [
        for (var k = 0; k < 24; k++)
          ((k * 300 + 100) / 3600.0, (k * 300 + 200) / 3600.0)
      ]);
      final c = correctRr(s.rr, rrTsMs: s.t);
      final m =
          rsaRespRate(c.nn, c.nnTimesMs, artifactFraction: 1 - c.cleanFraction);
      expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
      expect(m.note, contains('covered by clean beats'));
      expect(m.note, isNot(contains('alias')));
      expect(m.note, isNot(contains('beat rate too low')));
    });

    test('RSA: a sub-window\'s own ceiling comes from its median beat interval',
        () {
      // 55 bpm with a 25 s dropout every 150 s: every 300 s sub-window is
      // ~83 % covered — complete enough — but its span/(k−1) reads ~1.31 s
      // (~46 bpm), below the HF band. Only the median-NN ceiling keeps them.
      final s = gappyRsaNight(3, hours: 2, dropouts: [
        for (var k = 0; k < 48; k++)
          ((k * 150 + 60) / 3600.0, (k * 150 + 85) / 3600.0)
      ]);
      final c = correctRr(s.rr, rrTsMs: s.t);
      final m =
          rsaRespRate(c.nn, c.nnTimesMs, artifactFraction: 1 - c.cleanFraction);
      expect(m.present, isTrue, reason: m.note);
      expect(m.value!.brpm!, closeTo(15.0, 1.0));
      expect(m.value!.subwindows, 46);
      expect(m.value!.usableSubwindows, 46,
          reason: 'every sub-window is ≥ 80 % covered and resolvable');
    });

    test('RSA: slow-heart sub-windows past their own alias limit are kept only '
        'because their peak ignored a 16 bpm heart-rate drop', () {
      // 1.4 h at 56 bpm, then 0.6 h at 40 bpm (alias limit 10 br/min). Each
      // sub-window judges its own limit, so the slow stretch's 15 br/min peaks
      // are past it. Heart rate fell 16 bpm and the peak did not move — an
      // alias would have fallen 16 br/min — so the tracking test keeps them.
      final a =
          gappyRsaNight(5, hrBpm: 56, hours: 1.4, resp0Brpm: 15, resp1Brpm: 15);
      final b =
          gappyRsaNight(6, hrBpm: 40, hours: 0.6, resp0Brpm: 15, resp1Brpm: 15);
      final rr = [...a.rr, ...b.rr];
      final t = [...a.t, for (final x in b.t) a.t.last + x];
      final c = correctRr(rr, rrTsMs: t);
      final m =
          rsaRespRate(c.nn, c.nnTimesMs, artifactFraction: 1 - c.cleanFraction);
      expect(m.present, isTrue, reason: m.note);
      expect(m.value!.brpm!, closeTo(15.0, 1.0));
      expect(m.value!.usableSubwindows, m.value!.subwindows);
      expect(m.note, contains('did not follow heart rate'));
    });

    test(
        'RSA: the at-ceiling note names the rejecting sub-windows\' own '
        'ceilings', () {
      // A beat-to-beat alternation sits exactly at each sub-window's own
      // Nyquist, so every sub-window peaks at its ceiling: ~26 br/min in the
      // 52 bpm hour, ~29 in the 58 bpm hour (a 15-min gap between them). The
      // whole input's ceiling (~28) is neither.
      final rnd = math.Random(4);
      final nn = <double>[], t = <double>[];
      var tMs = 0.0;
      for (final hr in [52.0, 58.0]) {
        if (tMs > 0) tMs += 900e3;
        final end = tMs + 3600e3;
        while (tMs < end) {
          final v = 60000 / hr +
              (nn.length.isEven ? 30 : -30) +
              (rnd.nextDouble() - 0.5) * 0.5;
          tMs += v;
          nn.add(v);
          t.add(tMs);
        }
      }
      final m = rsaRespRate(nn, t, artifactFraction: 0);
      expect(m.present, isFalse, reason: 'got ${m.value?.brpm}');
      expect(m.note, contains('at/above'));
      final nums = RegExp(r'ceiling \(([0-9.]+)(?:–([0-9.]+))? br/min\)')
          .firstMatch(m.note!);
      expect(nums, isNotNull, reason: m.note);
      // The low end comes from the 52 bpm hour, the high end from the 58.
      expect(double.parse(nums!.group(1)!), inInclusiveRange(25.0, 27.0));
      expect(double.parse(nums.group(2) ?? '0'), inInclusiveRange(28.5, 30.0));
    });

    test(
        'RSA: slow breathing below the band floor is withheld, not published '
        'as the floor', () {
      // An hour of 7.5–9 br/min RSA (deep sleep / paced breathing) with a
      // 0.1 Hz Mayer wave. Only the skirt of the true peak is inside the
      // 9 br/min floor, so every sub-window agreed on ~9 br/min and it went
      // out at high confidence.
      RespEstimate? run(double brpm,
          {double spanMs = 3600e3, double artifactFraction = 0, int seed = 1}) {
        final rnd = math.Random(seed);
        final nn = <double>[], t = <double>[];
        var tMs = 0.0;
        while (tMs < spanMs) {
          final s = tMs / 1000;
          final v = 1000 +
              30 * math.sin(2 * math.pi * brpm / 60 * s) +
              10 * math.sin(2 * math.pi * 0.1 * s) +
              (rnd.nextDouble() * 20 - 10);
          tMs += v;
          nn.add(v);
          t.add(tMs);
        }
        final m = rsaRespRate(nn, t, artifactFraction: artifactFraction);
        if (m.present) return m.value;
        expect(m.note, isNotNull);
        return null;
      }

      for (final slow in [7.5, 8.0, 8.5, 9.0]) {
        final v = run(slow);
        expect(v, isNull, reason: 'true $slow br/min reported as ${v?.brpm}');
      }
      // In-band rates are unaffected.
      expect(run(10.0)?.brpm, closeTo(10.0, 0.3));
      expect(run(12.0)?.brpm, closeTo(12.0, 0.3));

      // A 3-min window has ~90 s sub-windows. The floor guard must not widen
      // with the coarser resolution: a true 10 br/min is still a measurement
      // there, while the slow-breathing skirt is still withheld.
      for (var seed = 1; seed <= 5; seed++) {
        final short10 =
            run(10.0, spanMs: 180e3, artifactFraction: 0.15, seed: seed);
        expect(short10?.brpm, closeTo(10.0, 0.5),
            reason: 'seed $seed: 3-min true 10 br/min was ${short10?.brpm}');
        final short8 =
            run(8.0, spanMs: 180e3, artifactFraction: 0.15, seed: seed);
        expect(short8, isNull,
            reason: 'seed $seed: 3-min true 8 br/min reported as '
                '${short8?.brpm}');
      }
    });

    test('RSA: confidence scales with usable sub-windows', () {
      final s = rsaNight(11);
      final c = correctRr(s.rr, rrTsMs: s.t);
      ({List<double> nn, List<double> t}) firstSec(double sec) {
        // through the first beat PAST [sec], so the span covers all of it
        final k =
            c.nnTimesMs.indexWhere((t) => t - c.nnTimesMs.first > sec * 1000) +
                1;
        return (nn: c.nn.sublist(0, k), t: c.nnTimesMs.sublist(0, k));
      }

      final full = rsaRespRate(c.nn, c.nnTimesMs, artifactFraction: 0);
      expect(full.confidence, greaterThan(0.85));
      expect(full.value!.usableSubwindows, full.value!.subwindows);
      final hour = firstSec(3600);
      final h = rsaRespRate(hour.nn, hour.t, artifactFraction: 0);
      expect(h.value!.usableSubwindows, 23);
      expect(h.confidence, greaterThanOrEqualTo(0.85));
      // 12 half-overlapping sub-windows are ~33 minutes, not an hour.
      final half = firstSec(1950);
      final m33 = rsaRespRate(half.nn, half.t, artifactFraction: 0);
      expect(m33.value!.usableSubwindows, 12);
      expect(m33.confidence, lessThan(0.6));
      final q = firstSec(900);
      final m15 = rsaRespRate(q.nn, q.t, artifactFraction: 0);
      expect(m15.present, isTrue, reason: m15.note);
      expect(m15.value!.usableSubwindows, 5);
      expect(m15.confidence, lessThanOrEqualTo(0.45),
          reason: 'five 5-min sub-windows are not a confident night');
      final j = m15.value!.toJson();
      expect(j['usable_subwindows'], 5);
      expect(j['subwindows'], 5);
    });

    test('RSA: absent on too-few beats -> null + confidence 0', () {
      final m =
          rsaRespRate([800, 810, 790], [800, 1610, 2400], artifactFraction: 0);
      expect(m.present, isFalse);
      expect(m.confidence, 0);
    });

    test('RIIV: 1 Hz ADC sinusoid at 0.2 Hz -> ~12 br/min', () {
      final s = syntheticRiivAdc(hz: 0.2, seconds: 150);
      final m = riivRespRate(s.adc, s.ts);
      expect(m.present, isTrue, reason: m.note);
      expect(m.value!.brpm!, closeTo(12, 1.0), reason: 'got ${m.value!.brpm}');
      expect(m.tier, Tier.relative);
    });

    test('RIIV: 0.25 Hz ADC -> ~15 br/min', () {
      final s = syntheticRiivAdc(hz: 0.25, seconds: 150);
      final m = riivRespRate(s.adc, s.ts);
      expect(m.present, isTrue, reason: m.note);
      expect(m.value!.brpm!, closeTo(15, 1.0));
    });

    test('Karlen SD-gate: agreeing RSA+RIIV fuse; disagreeing fall back', () {
      // Both ~15 br/min (0.25 Hz) -> agree -> fused.
      final rsa = syntheticRsaRr(modHz: 0.25, beats: 500);
      final corr = correctRr(rsa.rr);
      final mRsa = rsaRespRate(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      final adc = syntheticRiivAdc(hz: 0.25, seconds: 150);
      final mRiiv = riivRespRate(adc.adc, adc.ts);
      final fused = fuseRespRate(mRsa, mRiiv);
      expect(fused.present, isTrue);
      expect(fused.value!.agreed, isTrue);
      expect(fused.value!.decision, 'fused');
      expect(fused.value!.brpm!, closeTo(15, 1.5));
      // Fusion of two corroborating estimates is at least as confident.
      expect(fused.confidence, greaterThanOrEqualTo(mRsa.confidence));

      // Now disagree: RSA ~15, RIIV ~24 (0.40 Hz) -> SD-gate trips -> RSA-only.
      final adcHi = syntheticRiivAdc(hz: 0.40, seconds: 150);
      final mRiivHi = riivRespRate(adcHi.adc, adcHi.ts);
      final dis = fuseRespRate(mRsa, mRiivHi);
      expect(dis.present, isTrue);
      expect(dis.value!.agreed, isFalse);
      expect(dis.value!.decision, 'disagree');
      // Falls back to the validated primary (RSA).
      expect(dis.value!.brpm!, closeTo(15, 1.5));
    });

    test('Nyquist: a >30 br/min target is refused (no aliased rate)', () {
      // 0.45 Hz = 27 br/min still valid; push above Nyquist edge handling by
      // confirming we never report >= 30 br/min.
      final s = syntheticRiivAdc(hz: 0.45, seconds: 150);
      final m = riivRespRate(s.adc, s.ts);
      if (m.present) {
        expect(m.value!.brpm!, lessThan(30));
      }
    });

    test('ACAT/CVHR: injected periodic bradycardia cycles are counted', () {
      // Build 1 Hz HR with ~7 apnea-like cycles over ~7 min: baseline HR 60,
      // each cycle = a SMOOTH bradycardia (HR sags ~12 bpm) over ~20 s every
      // ~60 s. A gradual cyclic sag (not a step) is both physiologically
      // realistic for sleep-disordered breathing and survives the RR artifact
      // detector (which legitimately drops abrupt single-beat jumps).
      // We feed the detector an ALREADY-CLEAN NN series (the synthetic is
      // artifact-free by construction). This is the honest unit test of the
      // CVHR detector itself; in the live pipeline correctRr runs first, and
      // it legitimately cannot distinguish a gentle 1 Hz bradycardia swing from
      // a long beat (a stated 1 Hz limitation) — so the detector is validated
      // here on clean input rather than fighting the artifact gate.
      const cycleSec = 60;
      const nCycles = 7;
      const totalSec = cycleSec * nCycles; // 420 s
      final nn = <double>[];
      final nnTimes = <double>[];
      var t = 0.0;
      var s = 0;
      while (s < totalSec) {
        // Sinusoidal HR modulation: 60 ± 6 bpm, period = cycleSec.
        final hr =
            60.0 - 6.0 * math.sin(2 * math.pi * (s % cycleSec) / cycleSec);
        final r = 60000.0 / hr; // ms
        nn.add(r);
        t += r;
        nnTimes.add(t);
        s = (t / 1000.0).floor();
      }
      final m = cvhrApneaScreen(nn, nnTimes, artifactFraction: 0);
      expect(m.present, isTrue, reason: m.note);
      final v = m.value!;
      // We injected 7 cycles; allow detector edge effects (±2).
      expect(v.cycleCount, inInclusiveRange(5, 9),
          reason: 'detected ${v.cycleCount} CVHR cycles');
      expect(v.cvhrPerHour, greaterThan(0));
      // Honesty: it's a screen, never a diagnosis — note says so.
      expect(m.note!.toLowerCase(), contains('screen'));
    });

    test('CVHR: an off-wrist HOLE does not dilute the per-hour index', () {
      // an-motion-6. analyzedHours was the first-to-last beat SPAN and
      // _resampleLinear drew a straight line across the hole, so the identical
      // beats with a 2 h gap in the middle read 53.33/h instead of 80.00/h — a
      // 33% "improvement" in an apnea screen bought by taking the band off.
      const cycleSec = 60;
      final nn = <double>[];
      final nnTimes = <double>[];
      var t = 0.0;
      var s = 0;
      while (s < cycleSec * 14) {
        final hr =
            60.0 - 6.0 * math.sin(2 * math.pi * (s % cycleSec) / cycleSec);
        final r = 60000.0 / hr;
        nn.add(r);
        t += r;
        nnTimes.add(t);
        s = (t / 1000.0).floor();
      }
      final whole = cvhrApneaScreen(nn, nnTimes, artifactFraction: 0);

      // Same beats, second half displaced by a 2 h hole.
      final half = nnTimes.length ~/ 2;
      final gapped = [
        for (var i = 0; i < nnTimes.length; i++)
          i < half ? nnTimes[i] : nnTimes[i] + 2 * 3600 * 1000
      ];
      final holed = cvhrApneaScreen(nn, gapped, artifactFraction: 0);

      expect(holed.present, isTrue, reason: holed.note);
      expect(
          holed.value!.analyzedHours, closeTo(whole.value!.analyzedHours, 0.02),
          reason: 'the 2 h hole is not observed time');
      expect(holed.value!.cvhrPerHour, closeTo(whole.value!.cvhrPerHour, 3.0),
          reason: 'pre-fix this fell by a third');
    });

    test('CVHR: a few analysed minutes never publish at full confidence', () {
      // One 60 s dip in a short clean stretch read ~50 cycles/h at 0.85, tier
      // HIGH, because confidence only looked at the artifact fraction.
      List<double> times(List<double> nn) {
        var t = 0.0;
        return [for (final r in nn) t += r];
      }

      final nn = <double>[];
      var t = 0.0;
      while (t < 72000) {
        final s = t / 1000.0;
        final hr = s >= 6 && s < 66
            ? 60.0 - 6.0 * math.sin(2 * math.pi * (s - 6) / 60)
            : 60.0;
        final r = 60000.0 / hr;
        nn.add(r);
        t += r;
      }
      final short = cvhrApneaScreen(nn, times(nn), artifactFraction: 0);
      expect(short.present, isTrue, reason: short.note);
      expect(short.value!.analyzedHours, lessThan(0.05));
      expect(short.confidence, lessThan(0.05));
      expect(short.tier, Tier.estimate);

      // A full night of clean beats keeps the old ceiling.
      final night = List<double>.filled(5 * 3600, 1000.0);
      final full = cvhrApneaScreen(night, times(night), artifactFraction: 0);
      expect(full.present, isTrue, reason: full.note);
      expect(full.confidence, closeTo(0.85, 1e-9));
      expect(full.tier, Tier.high);
    });

    test('CVHR: no cycles means mean depth/width are ABSENT, not 0', () {
      // an-motion-7. They were non-nullable and filled with 0, serialising an
      // absence as a measurement.
      final rr = List<double>.filled(400, 1000.0);
      final jit = [
        for (var i = 0; i < rr.length; i++) rr[i] + (i.isEven ? 5 : -5)
      ];
      final corr = correctRr(jit);
      final m = cvhrApneaScreen(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      expect(m.value!.cycleCount, 0);
      expect(m.value!.meanDepthMs, isNull);
      expect(m.value!.meanWidthSec, isNull);
      expect(m.value!.toJson()['mean_depth_ms'], isNull);
    });

    test('CVHR: a steady (non-cyclic) RR yields ~0 cycles', () {
      final rr = List<double>.filled(400, 1000.0); // flat 60 bpm
      // add tiny jitter so correction has dispersion
      final jit = [
        for (var i = 0; i < rr.length; i++) rr[i] + (i.isEven ? 5 : -5)
      ];
      final corr = correctRr(jit);
      final m = cvhrApneaScreen(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      expect(m.present, isTrue, reason: m.note);
      expect(m.value!.cycleCount, lessThanOrEqualTo(1));
    });

    test('relative-ODI: injected red/IR dips are counted; never %SpO2', () {
      // 1 Hz red/IR over 600 s. Baseline AC/DC stable. Inject 5 desaturation
      // events: during each, the red AC/DC rises (R rises => oxygenation drops)
      // by adding extra variance to the red channel for ~20 s.
      const totalSec = 600;
      final red = <double>[];
      final ir = <double>[];
      final ts = <double>[];
      final rnd = math.Random(42);
      // event windows (start seconds)
      final events = [80, 200, 320, 440, 540];
      // Pulsatile carrier at 0.3 Hz (well below the 0.5 Hz Nyquist, so it
      // samples cleanly and yields a real rolling-σ AC term).
      const pulsHz = 0.3;
      for (var s = 0; s < totalSec; s++) {
        final inEvent = events.any((e) => s >= e && s < e + 20);
        // IR: steady pulsatile small variation.
        final irPuls =
            50 * math.sin(2 * math.pi * pulsHz * s) + rnd.nextDouble() * 5;
        ir.add(20000 + irPuls);
        // Red: baseline small variation; during an event, amplify red AC (the
        // ratio-of-ratios rises => relative desaturation).
        final redAmp = inEvent ? 400.0 : 60.0;
        final redPuls =
            redAmp * math.sin(2 * math.pi * pulsHz * s) + rnd.nextDouble() * 5;
        red.add(18000 + redPuls);
        ts.add(s.toDouble());
      }
      final m = relativeOdi(red, ir, ts, dipPct: 3.0, minAnalyzedHours: 0);
      expect(m.present, isTrue, reason: m.note);
      final v = m.value!;
      expect(v.dipCount, inInclusiveRange(3, 7),
          reason: 'counted ${v.dipCount} relative desaturations');
      expect(v.odiPerHour, greaterThan(0));
      // HONESTY: relative only, never an absolute %.
      expect(m.tier, Tier.relative);
      expect(v.toJson()['absolute_spo2'], isFalse);
      expect(m.note!.toLowerCase(), contains('never an absolute spo₂'));
    });

    test('relativeOdi: one minute of data is absent, not a ~60/h rate', () {
      final red = <double>[], ir = <double>[], ts = <double>[];
      for (var s = 0; s < 60; s++) {
        final w = math.sin(2 * math.pi * 0.3 * s);
        ir.add(20000 + 50 * w);
        red.add(18000 + (s >= 40 && s < 50 ? 400 : 60) * w);
        ts.add(s.toDouble());
      }
      expect(relativeOdi(red, ir, ts, dipPct: 3.0).present, isFalse);
    });

    test('relativeOdi: all-NaN ratios → honest absent, not a fabricated 0', () {
      // A perfectly CONSTANT IR channel makes acIr (rolling σ) = 0, so the
      // ratio-of-ratios is 0 for every sample and every relR entry is NaN.
      // meanRelR must NOT be reported as 0.0 — the whole screen is absent.
      const n = 300;
      final red = <double>[for (var i = 0; i < n; i++) 18000 + (i % 7) * 3.0];
      final ir = <double>[for (var i = 0; i < n; i++) 20000.0]; // constant
      final ts = <double>[for (var i = 0; i < n; i++) i.toDouble()];
      final m = relativeOdi(red, ir, ts, minAnalyzedHours: 0);
      expect(m.present, isFalse);
      expect(m.value, isNull);
      expect(m.tier, Tier.relative);
      expect(m.note, isNotNull);
    });

    test(
        'relativeOdi: red-channel dropout (all-zero red, IR fine) is '
        'excluded, never a fabricated ratio of 0', () {
      // 300 s. IR is pulsatile/normal throughout (never zero). Red is a
      // normal small-amplitude pulsatile baseline EXCEPT for a sustained
      // ~40 s all-zero run (a contact-loss/dropout signature) with no
      // genuine desaturation event anywhere. Before the fix, the zero-DC
      // window on red fabricated relR=0.0 (a real, non-NaN sample) whenever
      // rIr>0; after the fix it must be NaN like the symmetric IR-zero case.
      const n = 300;
      const pulsHz = 0.3;
      final rnd = math.Random(7);
      final red = <double>[];
      final ir = <double>[];
      final ts = <double>[];
      for (var s = 0; s < n; s++) {
        final irPuls =
            50 * math.sin(2 * math.pi * pulsHz * s) + rnd.nextDouble() * 5;
        ir.add(20000 + irPuls);
        final dropout = s >= 100 && s < 140;
        if (dropout) {
          red.add(0.0);
        } else {
          final redPuls =
              60 * math.sin(2 * math.pi * pulsHz * s) + rnd.nextDouble() * 5;
          red.add(18000 + redPuls);
        }
        ts.add(s.toDouble());
      }
      final m = relativeOdi(red, ir, ts, dipPct: 3.0, minAnalyzedHours: 0);
      expect(m.present, isTrue, reason: m.note);
      final v = m.value!;
      // The dropout window must have been excluded from the ratio series,
      // not counted as trusted — this is the direct signature of the bug:
      // a fabricated 0.0 would have been indistinguishable from a real
      // sample and trustedCoverage would read 1.0 despite the dropout.
      expect(v.trustedCoverage, lessThan(1.0),
          reason: 'the all-zero-red window must be excluded, not fabricated');
      expect(v.trustedCoverage, greaterThan(0.7));
    });

    test(
        'relativeOdi: a mid-night gap (charging break) does not dilute '
        'odiPerHour/burdenPct — observed-hours denominator, not raw span', () {
      // Two clean 300 s segments with 5 dips each, separated by a 2 h gap
      // (charging break) in ts. Same shape as cvhr_apnea's regression case.
      const pulsHz = 0.3;
      List<double> buildSegment(int startSec, math.Random rnd, List<int> events,
          List<double> red, List<double> ir, List<double> ts) {
        for (var s = 0; s < 300; s++) {
          final t = (startSec + s).toDouble();
          final inEvent = events.any((e) => s >= e && s < e + 20);
          final irPuls =
              50 * math.sin(2 * math.pi * pulsHz * s) + rnd.nextDouble() * 5;
          ir.add(20000 + irPuls);
          final redAmp = inEvent ? 400.0 : 60.0;
          final redPuls = redAmp * math.sin(2 * math.pi * pulsHz * s) +
              rnd.nextDouble() * 5;
          red.add(18000 + redPuls);
          ts.add(t);
        }
        return ts;
      }

      final events = [80, 200];
      const gapSec = 2 * 3600; // 2 h charging break

      // No-gap reference: same two segments back-to-back in TIME too, so the
      // per-segment dip pattern is identical and only the gap differs.
      final redNoGap = <double>[], irNoGap = <double>[], tsNoGap = <double>[];
      buildSegment(0, math.Random(1), events, redNoGap, irNoGap, tsNoGap);
      buildSegment(300, math.Random(2), events, redNoGap, irNoGap, tsNoGap);
      final noGap = relativeOdi(redNoGap, irNoGap, tsNoGap, dipPct: 3.0, minAnalyzedHours: 0);
      expect(noGap.present, isTrue, reason: noGap.note);

      final redGap = <double>[], irGap = <double>[], tsGap = <double>[];
      buildSegment(0, math.Random(1), events, redGap, irGap, tsGap);
      buildSegment(300 + gapSec, math.Random(2), events, redGap, irGap, tsGap);
      final gapped = relativeOdi(redGap, irGap, tsGap, dipPct: 3.0, minAnalyzedHours: 0);
      expect(gapped.present, isTrue, reason: gapped.note);

      // Observed hours must equal the summed segment spans (≈ 2 * 300 s),
      // NOT the raw first-to-last span (≈ 2h + 600s).
      expect(gapped.value!.analyzedHours,
          closeTo(noGap.value!.analyzedHours, 0.01),
          reason: 'gap must not inflate the observed-hours denominator');

      // Same dip pattern per segment ⇒ the same dip count and (within
      // rounding) the same rate — a diluted denominator would read LOWER.
      expect(gapped.value!.dipCount, noGap.value!.dipCount);
      expect(gapped.value!.odiPerHour,
          closeTo(noGap.value!.odiPerHour, noGap.value!.odiPerHour * 0.15));
      expect(gapped.value!.burdenPct,
          closeTo(noGap.value!.burdenPct, noGap.value!.burdenPct * 0.15));
    });

    test(
        'relativeOdi: a DC/perfusion-baseline jump across a gap does not '
        'fabricate a spurious dip at the boundary', () {
      // Two flat, dip-free segments at DIFFERENT DC baselines (a perfusion
      // shift after re-donning the band), separated by a gap. If the rolling
      // AC/DC or baseline window ever blended across the gap, the jump would
      // be scored as a desaturation right at the boundary.
      const pulsHz = 0.3;
      final red = <double>[], ir = <double>[], ts = <double>[];
      // No noise here on purpose: this isolates the boundary-blending bug
      // from ordinary sample noise, which can itself cross a tight 3%
      // threshold and would make the assertion flaky for the wrong reason.
      for (var s = 0; s < 300; s++) {
        final irPuls = 50 * math.sin(2 * math.pi * pulsHz * s);
        ir.add(20000 + irPuls);
        final redPuls = 60 * math.sin(2 * math.pi * pulsHz * s);
        red.add(18000 + redPuls); // low DC baseline
        ts.add(s.toDouble());
      }
      const gapSec = 3600;
      for (var s = 0; s < 300; s++) {
        final t = (300 + gapSec + s).toDouble();
        final irPuls = 50 * math.sin(2 * math.pi * pulsHz * s);
        ir.add(20000 + irPuls);
        final redPuls = 60 * math.sin(2 * math.pi * pulsHz * s);
        red.add(30000 + redPuls); // DC baseline jumps ~67% higher
        ts.add(t);
      }
      final m = relativeOdi(red, ir, ts, dipPct: 3.0, minAnalyzedHours: 0);
      expect(m.present, isTrue, reason: m.note);
      expect(m.value!.dipCount, 0,
          reason: 'a DC baseline jump across a gap must never be scored as '
              'a desaturation at the segment boundary');
    });

    test(
        'relativeOdi: default maxGapSec is a no-op on gap-free input '
        '(regression guard)', () {
      const totalSec = 600;
      final red = <double>[];
      final ir = <double>[];
      final ts = <double>[];
      final rnd = math.Random(42);
      final events = [80, 200, 320, 440, 540];
      const pulsHz = 0.3;
      for (var s = 0; s < totalSec; s++) {
        final inEvent = events.any((e) => s >= e && s < e + 20);
        final irPuls =
            50 * math.sin(2 * math.pi * pulsHz * s) + rnd.nextDouble() * 5;
        ir.add(20000 + irPuls);
        final redAmp = inEvent ? 400.0 : 60.0;
        final redPuls =
            redAmp * math.sin(2 * math.pi * pulsHz * s) + rnd.nextDouble() * 5;
        red.add(18000 + redPuls);
        ts.add(s.toDouble());
      }
      final m = relativeOdi(red, ir, ts, dipPct: 3.0, minAnalyzedHours: 0);
      expect(m.present, isTrue, reason: m.note);
      expect(m.value!.dipCount, inInclusiveRange(3, 7));
      // span is (totalSec-1) seconds (ts runs 0..totalSec-1 inclusive) —
      // same first-to-last-span semantics as before this fix, just now
      // computed as a single observed segment instead of the raw ts delta.
      expect(m.value!.analyzedHours, closeTo((totalSec - 1) / 3600.0, 1e-9));
    });

    test('BRV: variable breathing rates -> CV>0 + Theil-Sen slope', () {
      final brpm = [14.0, 15.0, 13.0, 16.0, 12.0, 17.0, 11.0];
      final m = breathingRateVariability(brpm);
      expect(m.present, isTrue);
      expect(m.value!.sdBrpm, greaterThan(0));
      expect(m.value!.cv, greaterThan(0));
      expect(m.value!.trendSlope, isNotNull);
      // monotone-ish spread, slope sign is the robust trend
      expect(m.value!.nWindows, 7);
    });

    test('BRV: <3 windows -> absent', () {
      final m = breathingRateVariability([14, 15]);
      expect(m.present, isFalse);
      expect(m.confidence, 0);
    });
  });

  // -------------------------------------------------------------------------
  // 2. PLAUSIBILITY on the real capture (no oracle).
  // -------------------------------------------------------------------------
  group('real-capture plausibility (whoop_hist.jsonl)', () {
    final histFile = File('../whoop_hist.jsonl');

    test('decode + run the respiration family; sane, no crash', () {
      if (!histFile.existsSync()) {
        markTestSkipped('whoop_hist.jsonl not found beside the repo');
        return;
      }
      final lines =
          histFile.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();

      final rrMs = <double>[];
      final green = <double>[];
      final red = <double>[];
      final ir = <double>[];
      final ts = <double>[];
      var firstTs = 0, lastTs = 0;

      for (final line in lines) {
        final obj = jsonDecode(line) as Map<String, dynamic>;
        if (obj['t'] != 24) continue;
        final r = parseR24(hexToBytes(obj['hex'] as String));
        if (r == null) continue;
        if (firstTs == 0) firstTs = r.tsEpoch;
        lastTs = r.tsEpoch;
        for (final rr in r.rrIntervalsMs) {
          if (rr > 0) rrMs.add(rr.toDouble());
        }
        green.add(r.ppgGreen.toDouble());
        red.add(r.spo2RedRaw.toDouble());
        ir.add(r.spo2IrRaw.toDouble());
        ts.add((r.tsEpoch - firstTs).toDouble());
      }
      final spanSec = lastTs - firstTs;
      // ignore: avoid_print
      print('REAL resp: rrBeats=${rrMs.length} adcN=${green.length} '
          'spanSec=$spanSec');

      // --- RSA respiratory rate ---
      final corr = correctRr(rrMs);
      final rsa = rsaRespRate(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      // ignore: avoid_print
      print('REAL RSA: present=${rsa.present} '
          'brpm=${rsa.value?.brpm?.toStringAsFixed(1)} '
          'conf=${rsa.confidence.toStringAsFixed(2)} note=${rsa.note}');
      if (rsa.present) {
        // plausible adult resting/active respiratory range on a 1 Hz signal.
        expect(rsa.value!.brpm!, inInclusiveRange(6, 30),
            reason: 'RSA respiratory rate plausible');
      }

      // --- RIIV from green ADC ---
      final riiv = riivRespRate(green, ts);
      // ignore: avoid_print
      print('REAL RIIV: present=${riiv.present} '
          'brpm=${riiv.value?.brpm?.toStringAsFixed(1)}');
      if (riiv.present) {
        expect(riiv.value!.brpm!, inInclusiveRange(6, 30));
      }

      // --- fusion never crashes ---
      final fused = fuseRespRate(rsa, riiv);
      // ignore: avoid_print
      print('REAL fused: present=${fused.present} '
          'decision=${fused.value?.decision} '
          'brpm=${fused.value?.brpm?.toStringAsFixed(1)}');
      expect(fused, isNotNull);
      if (fused.present) {
        expect(fused.value!.brpm!, inInclusiveRange(6, 30));
      }

      // --- CVHR screen runs on the short snippet (mostly synthetic-validated)
      final cvhr = cvhrApneaScreen(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      // ignore: avoid_print
      print('REAL CVHR: present=${cvhr.present} '
          'cycles=${cvhr.value?.cycleCount} '
          'perHour=${cvhr.value?.cvhrPerHour.toStringAsFixed(2)} '
          '(short snippet — apnea screen synthetic-validated)');
      expect(cvhr, isNotNull);
      if (cvhr.present) {
        expect(cvhr.value!.cvhrPerHour, greaterThanOrEqualTo(0));
        expect(cvhr.note!.toLowerCase(), contains('screen'));
      }

      // --- relative ODI never emits a % and never crashes ---
      final odi = relativeOdi(red, ir, ts, minAnalyzedHours: 0);
      // ignore: avoid_print
      print('REAL relODI: present=${odi.present} '
          'dips=${odi.value?.dipCount} '
          'meanRelR=${odi.value?.meanRelR.toStringAsFixed(4)}');
      expect(odi, isNotNull);
      if (odi.present) {
        expect(odi.tier, Tier.relative);
        expect(odi.value!.toJson()['absolute_spo2'], isFalse);
        expect(odi.value!.odiPerHour, greaterThanOrEqualTo(0));
      }
    });
  });

  // -------------------------------------------------------------------------
  // REGRESSION: brpm, peak_hz and power inside one RespEstimate must come from
  // ONE source. brpm used to be median(peaks) across the three spectral grids
  // while peakHz/power came from the highest-POWER grid, so `peak_hz * 60` and
  // `brpm` disagreed inside a single result.
  // -------------------------------------------------------------------------
  group('rsaRespRate — internally consistent output (regression)', () {
    for (final hz in const [0.25, 0.20, 0.30]) {
      test('modHz=$hz: peak_hz * 60 == brpm exactly', () {
        final s = syntheticRsaRr(modHz: hz, beats: 500);
        final corr = correctRr(s.rr);
        final m = rsaRespRate(corr.nn, corr.nnTimesMs,
            artifactFraction: 1 - corr.cleanFraction);
        expect(m.present, isTrue, reason: m.note);
        final v = m.value!;
        expect(v.brpm, isNotNull);
        expect(v.peakHz, isNotNull);
        expect(v.power, isNotNull);
        expect(v.peakHz! * 60.0, closeTo(v.brpm!, 1e-9),
            reason: 'brpm ${v.brpm} vs peak_hz*60 ${v.peakHz! * 60}');
        // The reported rate must still be the right one.
        expect(v.brpm!, closeTo(hz * 60.0, 1.5));
      });
    }

    test('the JSON pair round-trips consistently', () {
      final s = syntheticRsaRr(modHz: 0.25, beats: 500);
      final corr = correctRr(s.rr);
      final m = rsaRespRate(corr.nn, corr.nnTimesMs,
          artifactFraction: 1 - corr.cleanFraction);
      final j = m.value!.toJson();
      expect(
          (j['peak_hz'] as double) * 60.0, closeTo(j['brpm'] as double, 1e-4));
    });
  });
}

// ---------------------------------------------------------------------------
// RESP-01 / RESP-02 (gate half) — the 30-night personal CVHR distribution.
// ---------------------------------------------------------------------------
void _resp01Tests() {
  CvhrNight night(int day, double perHour,
          {double hours = 7, bool irregular = false}) =>
      CvhrNight(
        dayKey: '2026-01-${day.toString().padLeft(2, '0')}',
        cvhrPerHour: perHour,
        analyzedHours: hours,
        irregularRhythm: irregular,
      );

  group('RESP-01 personal distribution', () {
    test('under 5 qualifying nights is ABSENT with a machine-readable note',
        () {
      final m = cvhrPersonalDistribution([
        for (var d = 1; d <= 4; d++) night(d, 10),
      ]);
      expect(m.present, isFalse);
      expect(m.value, isNull);
      expect(m.note, contains('need_baseline:nights=4/5'));
    });

    test('thin nights (<4 analyzed hours) never weigh on the screen', () {
      final m = cvhrPersonalDistribution([
        for (var d = 1; d <= 5; d++) night(d, 10),
        for (var d = 6; d <= 10; d++) night(d, 90, hours: 1),
      ]);
      expect(m.present, isTrue);
      expect(m.value!.nightsUsed, 5);
      expect(m.value!.nightsExcludedThin, 5);
      expect(m.value!.weightedMean, closeTo(10, 1e-9));
    });

    test(
        'RESP-02 cross-gate: irregular-rhythm nights are EXCLUDED, not weighted',
        () {
      final withAf = cvhrPersonalDistribution([
        for (var d = 1; d <= 5; d++) night(d, 10),
        night(6, 200, irregular: true),
      ]);
      expect(withAf.value!.nightsUsed, 5);
      expect(withAf.value!.nightsExcludedIrregular, 1);
      // the AF night's 200/h moved nothing
      expect(withAf.value!.weightedMean, closeTo(10, 1e-9));
    });

    test('nights are weighted by their OWN analyzed hours', () {
      final m = cvhrPersonalDistribution([
        night(1, 20, hours: 8),
        night(2, 10, hours: 4),
        night(3, 10, hours: 4),
        night(4, 10, hours: 4),
        night(5, 10, hours: 4),
      ]);
      // unweighted mean would be 12.0; hours-weighted is 20*8+10*16 over 24
      expect(m.value!.weightedMean, closeTo((20 * 8 + 10 * 16) / 24, 1e-9));
    });

    test('the only comparison is against the user own retained spread', () {
      final quiet = cvhrPersonalDistribution([
        for (var d = 1; d <= 10; d++) night(d, 10),
      ]);
      expect(quiet.value!.aboveOwnUsual, isFalse);
      final rising = cvhrPersonalDistribution([
        for (var d = 1; d <= 8; d++) night(d, 5),
        night(9, 40),
        night(10, 40),
        night(11, 40),
      ]);
      expect(rising.value!.aboveOwnUsual, isTrue);
      // and it still refuses to be an AHI or a severity
      expect(rising.toJson().toString(), isNot(contains('ahi')));
    });

    test('a wear gap does not pull months-old nights into the window', () {
      CvhrNight at(String day, double perHour) =>
          CvhrNight(dayKey: day, cvhrPerHour: perHour, analyzedHours: 7);
      final june = [
        for (var d = 1; d <= 30; d++)
          at('2026-06-${d.toString().padLeft(2, '0')}', 20),
      ];
      // Four nights back after three months off: too few to say anything,
      // rather than 26 June nights standing in for "your usual".
      final back = cvhrPersonalDistribution([
        ...june,
        for (var d = 1; d <= 4; d++) at('2026-10-0$d', 2),
      ]);
      expect(back.present, isFalse);
      expect(back.note, contains('need_baseline:nights=4/5'));

      // Once there are enough, the screen describes only the new nights.
      final settled = cvhrPersonalDistribution([
        ...june,
        for (var d = 1; d <= 6; d++) at('2026-10-0$d', 2),
      ]);
      expect(settled.value!.nightsUsed, 6);
      expect(settled.value!.recentWeightedMean, closeTo(2, 1e-9));
      expect(settled.value!.quartiles, everyElement(closeTo(2, 1e-9)));
      expect(settled.note, contains('in the last 30 days'));
    });

    test('the window spans 30 calendar days ending on the newest night', () {
      final m = cvhrPersonalDistribution([
        CvhrNight(dayKey: '2026-02-01', cvhrPerHour: 99, analyzedHours: 7),
        for (var d = 3; d <= 7; d++)
          CvhrNight(dayKey: '2026-03-0$d', cvhrPerHour: 10, analyzedHours: 7),
      ]);
      // 2026-02-01 is 34 days before 2026-03-07.
      expect(m.value!.nightsUsed, 5);
      expect(m.value!.weightedMean, closeTo(10, 1e-9));
      final edge = cvhrPersonalDistribution([
        CvhrNight(dayKey: '2026-02-06', cvhrPerHour: 40, analyzedHours: 7),
        for (var d = 3; d <= 7; d++)
          CvhrNight(dayKey: '2026-03-0$d', cvhrPerHour: 10, analyzedHours: 7),
      ]);
      // 2026-02-06 is 29 days before 2026-03-07: inside.
      expect(edge.value!.nightsUsed, 6);
    });

    test('night-to-night noise is not "running higher"', () {
      // 0.05/h over the old all-nights p75, recent nights inside the range.
      final noise = cvhrPersonalDistribution([
        night(1, 4.8),
        night(2, 5.1),
        night(3, 4.9),
        night(4, 5.3),
        night(5, 5.4),
      ]);
      expect(noise.value!.aboveOwnUsual, isNot(isTrue));
      // A single high newest night is not its own evidence, at the floor or
      // a few nights past it.
      for (final n in [5, 6, 8, 12]) {
        final oneHigh = cvhrPersonalDistribution([
          for (var d = 1; d < n; d++) night(d, 5),
          night(n, 9),
        ]);
        expect(oneHigh.value!.aboveOwnUsual, isNot(isTrue), reason: 'n=$n');
      }
      // Recent nights inside an older, noisier spread stay quiet.
      final spread = cvhrPersonalDistribution([
        for (var d = 1; d <= 9; d++) night(d, d.isEven ? 4 : 12),
        night(10, 13),
        night(11, 12),
        night(12, 13),
      ]);
      expect(spread.value!.aboveOwnUsual, isFalse);
    });

    test('too few older nights says nothing comparative', () {
      // 8 nights: 3 recent, 5 older — under the reference floor however
      // large the jump.
      final m = cvhrPersonalDistribution([
        for (var d = 1; d <= 5; d++) night(d, 5),
        for (var d = 6; d <= 8; d++) night(d, 40),
      ]);
      expect(m.present, isTrue);
      // null, not false: false would read as "stayed inside your range".
      expect(m.value!.aboveOwnUsual, isNull);
      expect(m.value!.toJson()['above_own_usual'], isNull);
      // one more older night and the same jump reads.
      final enough = cvhrPersonalDistribution([
        for (var d = 1; d <= 6; d++) night(d, 5),
        for (var d = 7; d <= 9; d++) night(d, 40),
      ]);
      expect(enough.value!.aboveOwnUsual, isTrue);
    });

    test('a re-derived day counts once', () {
      final m = cvhrPersonalDistribution([
        for (var d = 1; d <= 5; d++) night(d, 10),
        night(5, 10),
      ]);
      expect(m.value!.nightsUsed, 5);
    });
  });
}
