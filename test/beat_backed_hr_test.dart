// A band that stops finding beats can keep reporting a heart rate, and the
// overnight low lands on it. Synthetic 1 Hz nights.

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

const int _t0 = 1700000000;

/// Four hours at [bpm], with [lowBpm] reported from 2:00 to 2:30. Beats run
/// through the whole night, except in that half hour when [lowHasBeats] is off.
({List<double> hr, List<double> ts, List<double> rr, List<double> rrTs}) _night(
    {double bpm = 70, double lowBpm = 45, bool lowHasBeats = false}) {
  const n = 4 * 3600;
  bool low(num s) => s >= 7200 && s < 9000;
  final rr = <double>[], rrTs = <double>[];
  for (var t = 0.0; t < n;) {
    final step = 60 / (low(t) ? lowBpm : bpm);
    t += step;
    if (t >= n || (low(t) && !lowHasBeats)) continue;
    rr.add(step * 1000);
    rrTs.add((_t0 + t) * 1000);
  }
  return (
    hr: [for (var s = 0; s < n; s++) low(s) ? lowBpm : bpm],
    ts: [for (var s = 0; s < n; s++) (_t0 + s).toDouble()],
    rr: rr,
    rrTs: rrTs,
  );
}

double _rhr(List<double> hr, List<double> ts) =>
    nocturnalRhr(hr, tsSec: ts).value!.low30Mean;

void main() {
  test('a low stretch with no beats behind it does not set the resting HR', () {
    final n = _night();
    expect(_rhr(n.hr, n.ts), closeTo(45, 0.5));
    final hr = beatBackedHr(n.hr, n.ts, n.rr, n.rrTs);
    expect(_rhr(hr, n.ts), closeTo(70, 1.5));
    expect(hr[8100], 0);
    expect(hr.sublist(0, 7000), n.hr.sublist(0, 7000));
  });

  test('a slow heart that the beats confirm is kept', () {
    final n = _night(lowHasBeats: true);
    expect(beatBackedHr(n.hr, n.ts, n.rr, n.rrTs), n.hr);
  });

  test('a device that reports few or no beats is left alone', () {
    final n = _night();
    expect(beatBackedHr(n.hr, n.ts, const [], const []), n.hr);
    final few = [for (var i = 0; i < n.rr.length; i += 3) i];
    expect(
        beatBackedHr(n.hr, n.ts, [for (final i in few) n.rr[i]],
            [for (final i in few) n.rrTs[i]]),
        n.hr);
  });

  test('beat order does not matter, and bad input comes back as it was', () {
    final n = _night();
    expect(
        beatBackedHr(n.hr, n.ts, n.rr.reversed.toList(),
            n.rrTs.reversed.toList()),
        beatBackedHr(n.hr, n.ts, n.rr, n.rrTs));
    expect(beatBackedHr(const [], const [], n.rr, n.rrTs), isEmpty);
    expect(beatBackedHr(n.hr, n.ts, n.rr, const []), n.hr);
  });

  // One beat a second, a share of them present: the last one that is under
  // each limit and the first that is not.
  List<double> run(bool Function(int s) beat, {bool glitch = false}) {
    const n = 4 * 3600;
    final at = [for (var s = 0; s < n; s++) if (beat(s)) s];
    return beatBackedHr(
        List.filled(n, 60), [for (var s = 0; s < n; s++) (_t0 + s).toDouble()],
        [for (final _ in at) 1000, if (glitch) 65535],
        [for (final s in at) (_t0 + s) * 1000, if (glitch) _t0 * 1000 + 5000]);
  }

  test('local share: under a quarter of the beats drops the reading', () {
    // The window around 8000 is 7850..8150, 301 s: 75.25 s is a quarter.
    bool rest(int s) => s < 7000 || s >= 9000;
    expect(run((s) => rest(s) || (s >= 7950 && s < 8025))[8000], 0);
    expect(run((s) => rest(s) || (s >= 7950 && s < 8026))[8000], 60);
  });

  test('night share: under half the beats leaves the night alone', () {
    // 7200 s is half the night. Everything after the beats has none.
    expect(run((s) => s < 7199)[14000], 60);
    expect(run((s) => s < 7200)[14000], 0);
    // A sentinel interval is not beat-time and cannot tip it over.
    expect(run((s) => s < 7199, glitch: true)[14000], 60);
  });
}
