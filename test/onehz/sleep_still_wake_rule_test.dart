// Wake that rests on heart rate alone, on a wrist that never moves, is not
// scored as wake (wrist actigraphy calls immobility sleep). With movement it
// still is.
import 'dart:math' as math;
import 'package:test/test.dart';
import 'package:openstrap_analytics/onehz.dart';

const _t0 = 1796509108;
const _span = 6 * 3600;
const _blockStart = 3 * 3600, _blockEnd = 3 * 3600 + 900; // 15 min

/// 6 h of still sleep at ~52 bpm with a 15 min block at ~76 bpm. [moves] adds
/// real wrist movement across that block.
int _wakeSeconds({required bool moves}) {
  final r = math.Random(5);
  final accel = <AccelSample>[];
  final hr = <double>[];
  final rr = <double>[];
  final rrTs = <double>[];
  for (var k = 0; k < _span; k++) {
    final inBlock = k >= _blockStart && k < _blockEnd;
    final shake = moves && inBlock ? 0.35 * (r.nextDouble() - 0.5) : 0.003 * (r.nextDouble() - 0.5);
    accel.add(AccelSample((_t0 + k) * 1000.0, shake, 0.2 + shake, 0.97));
    final bpm = (inBlock ? 76.0 : 52.0) + 2 * (r.nextDouble() - 0.5);
    hr.add(bpm);
    rr.add(60000 / bpm + 30 * (r.nextDouble() - 0.5));
    rrTs.add((_t0 + k) * 1000.0);
  }
  final s = segmentSleep(accel, hr,
      rrMs: rr,
      rrTsMs: rrTs,
      forcedWindow: (onsetSec: _t0, offsetSec: _t0 + _span));
  return s.stages4.where((x) => x == 'wake').length;
}

void main() {
  final saved = cardioUserProfile;
  final savedRule = cardioWakeNeedsMotion;
  tearDown(() {
    cardioUserProfile = saved;
    cardioWakeNeedsMotion = savedRule;
  });

  test('HR-only wake on a still wrist is dropped; with movement it stays', () {
    cardioUserProfile = null;
    cardioWakeNeedsMotion = false;
    final before = _wakeSeconds(moves: false);
    expect(before, greaterThan(8 * 60), reason: 'the old behaviour scores it wake');
    cardioWakeNeedsMotion = true;
    expect(_wakeSeconds(moves: false), lessThan(2 * 60));
    expect(_wakeSeconds(moves: true), greaterThan(8 * 60));
  });

  test('movement in the next recording segment does not rescue a wake run', () {
    cardioUserProfile = null;
    cardioWakeNeedsMotion = true;
    final r = math.Random(9);
    final grav = <GravTs>[];
    final hr = <HrTs>[];
    final rr = <RrTs>[];
    // segment A ends half way into an epoch, so its last epoch is real data and
    // sits next to segment B's first epochs in the pooled arrays
    const segA = 5415, gap = 150, total = 10800;
    // a still wrist is not equally still every minute; constant-amplitude noise
    // would let its own tail epochs pass for movement
    final amp = [for (var i = 0; i <= total ~/ 60; i++) 0.001 + 0.008 * r.nextDouble()];
    for (var k = 0; k < total; k++) {
      if (k >= segA && k < segA + gap) continue; // a hole past the carry bound
      final ts = _t0 + k;
      final moving = k >= segA + gap && k < segA + gap + 90; // start of segment B
      final shake = (moving ? 0.35 : amp[k ~/ 60]) * (r.nextDouble() - 0.5);
      grav.add(GravTs(ts, shake, 0.2 + shake, 0.97));
      final highHr = k >= segA - 600 && k < segA; // last 10 min of segment A
      final bpm = (highHr ? 76.0 : 52.0) + 2 * (r.nextDouble() - 0.5);
      hr.add(HrTs(ts, bpm));
      rr.add(RrTs(ts, 60000 / bpm + 30 * (r.nextDouble() - 0.5)));
    }
    final s = AdvancedSleepStager.stageWindow(_t0, _t0 + total, grav, hr, rr: rr);
    var wake = 0;
    for (final seg in s.stages) {
      final a = math.max(seg.start, _t0 + segA - 600), b = math.min(seg.end, _t0 + segA + 60);
      if (seg.stage == 'wake' && b > a) wake += b - a;
    }
    expect(wake, lessThan(2 * 60),
        reason: 'the 10 min HR-only block ends segment A; B\'s movement is a different recording');
  });
}
