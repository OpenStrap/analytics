// A still wrist whose HR sits well above the sleeper's usual level for the
// first hours of the night must not turn into one long wake block just because
// a rolling user profile exists. Real case: 22-night profile (sleeping median
// 55.6, arousal 61.6), still wrist, HR 72-75 for ~3 h then 58-60: the profile
// blend pulled the arousal gate to ~71 and 4.4 h of the night read as wake.
import 'dart:math' as math;
import 'package:test/test.dart';
import 'package:openstrap_analytics/onehz.dart';

const _t0 = 1796509108;

SleepSegmentation _night() {
  final r = math.Random(11);
  const span = 8 * 3600;
  final accel = <AccelSample>[];
  final hr = <double>[];
  final rr = <double>[];
  final rrTs = <double>[];
  for (var k = 0; k < span; k++) {
    final base = k < 3 * 3600 ? 74.0 : 58.0;
    final bpm = base + 3 * (r.nextDouble() - 0.5);
    accel.add(AccelSample((_t0 + k) * 1000.0, 0.003 * (r.nextDouble() - 0.5),
        0.2 + 0.003 * (r.nextDouble() - 0.5), 0.97));
    hr.add(bpm);
    rr.add(60000 / bpm + 30 * (r.nextDouble() - 0.5));
    rrTs.add((_t0 + k) * 1000.0);
  }
  return segmentSleep(accel, hr,
      rrMs: rr,
      rrTsMs: rrTs,
      forcedWindow: (onsetSec: _t0, offsetSec: _t0 + span));
}

void main() {
  test('profile blend does not turn a still, high-HR early night into wake', () {
    final saved = cardioUserProfile;
    final savedRule = cardioWakeNeedsMotion;
    addTearDown(() {
      cardioUserProfile = saved;
      cardioWakeNeedsMotion = savedRule;
    });
    // the profile change is under test here, not the motion rule
    cardioWakeNeedsMotion = false;
    cardioUserProfile = null;
    final cold = _night().tstSec!;
    cardioUserProfile = const SleepUserProfile(
        nights: 22, hrSleepMedian: 55.6, hrArousal: 61.6, hrFloorP25: 53.0);
    final warm = _night().tstSec!;
    const need = 7 * 3600; // of 8 h in bed
    expect(cold, greaterThan(need));
    expect(warm, greaterThan(need), reason: 'tst cold $cold s, with profile $warm s');
  });
}
