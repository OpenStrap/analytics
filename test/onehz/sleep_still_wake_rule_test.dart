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
}
