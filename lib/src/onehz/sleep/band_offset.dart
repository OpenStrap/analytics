// BAND-STATE NIGHT END AND LEAD — corroboration, never a source.
//
// Gen5/MG R18 body 60 bits 4-5 carry the band's own coarse envelope:
// 0 wake, 1 still, 2 sleep, 3 up ("up" only after sleep, "still" only between
// wake and sleep). No stages, lags onset, so it never creates a night and
// never stages sleep.
// Two uses. The END: when the band reports SLEEP for the LAST time inside our window and
// then stays awake (UP/WAKE), continuously observed, for the rest of it, the
// remainder was a lie-in. Never "first UP": mid-night UP runs of 16-28 min that
// return to SLEEP are normal. STILL is the band's own "maybe settling": it ends
// in SLEEP (a re-settle) or goes back to WAKE (lying still, awake). Only a tail
// whose STILL runs all went back to awake is a lie-in.
// The LEAD: while the band still reports WAKE at the start of our window, the
// wearer was lying awake (see [bandAwakeLeadSec]).
//
// Two shapes exist for the same signal in this package: this POSITIONAL
// List<int> (1:1 with the 1 Hz arrays, -1 absent) and
// AdvancedSleepStager.detectSleep's [ts, state] pairs. Same codes.

import 'dart:math' as math;

import '../util.dart' show lowerBoundInt;

const int kBandStateWake = 0;
const int kBandStateSleep = 2;
const int kBandStateStill = 1;
const int kMinBandStateCoveragePct = 80;
const int kMinBandTailCoveragePct = 95;
const int kMaxBandTailGapSec = 300;
const int kMaxBandTailStillSec = 60; // STILL left open at the window's end

/// A longer STILL run may be sleep the band never confirmed, so it refuses the
/// trim. Engineering guard, not a published threshold.
const int kMaxBandTailStillRunSec = 30 * 60;
const int kMinBandOffsetTrimSec = 600;

/// How late the band may be in noticing that sleep began. ESTIMATE, from
/// reports of about ten minutes (analytics #157), not from labelled nights.
const int kBandOnsetLagSec = 600;

/// Least SLEEP (s) the band must report in the night before its WAKE counts: a
/// stray second is not a band that followed the night. ESTIMATE.
const int kMinBandSleepSec = 600;

/// The night's new end (same convention as the chosen group's `end`), or null.
///
/// [tsSec] ascending, 1:1 with [bandState]; a state outside 0..3 is ABSENT.
int? bandTrimmedOffsetSec({
  required int startSec,
  required int endSec,
  required List<int> tsSec,
  required List<int> bandState,
  int minNightSec = 3 * 3600,
}) {
  if (endSec <= startSec || tsSec.length != bandState.length) return null;
  bool known(int s) => s >= 0 && s <= 3;

  final first = lowerBoundInt(tsSec, startSec);

  var knownSec = 0;
  int? lastSleepSec;
  int? lastCounted; // tsSec is ascending: count each distinct second once
  for (var k = first; k < tsSec.length && tsSec[k] < endSec; k++) {
    if (!known(bandState[k])) continue;
    if (tsSec[k] != lastCounted) {
      knownSec++;
      lastCounted = tsSec[k];
    }
    if (bandState[k] == kBandStateSleep) lastSleepSec = tsSec[k];
  }
  if (lastSleepSec == null) return null;
  if (knownSec * 100 < (endSec - startSec) * kMinBandStateCoveragePct) return null;

  final newEnd = lastSleepSec + 1;
  final tailSec = endSec - newEnd;
  if (tailSec < kMinBandOffsetTrimSec) return null;
  if (newEnd - startSec < minNightSec) return null;

  // The tail must be continuously observed awake: coverage, longest hole
  // (leading, internal and trailing all count) and no re-settling.
  var tailKnown = 0, maxGap = 0;
  int? stillFrom; // start of the STILL run in progress
  var prevKnownTs = lastSleepSec; // the last SLEEP second itself was observed
  int? lastTailCounted;
  for (var k = first; k < tsSec.length && tsSec[k] < endSec; k++) {
    final t = tsSec[k];
    if (t < newEnd || !known(bandState[k])) continue;
    if (bandState[k] == kBandStateStill) {
      stillFrom ??= t;
    } else if (stillFrom != null) {
      if (t - stillFrom > kMaxBandTailStillRunSec) return null;
      stillFrom = null;
    }
    if (t == lastTailCounted) continue;
    lastTailCounted = t;
    tailKnown++;
    final gap = t - prevKnownTs - 1;
    if (gap > maxGap) maxGap = gap;
    prevKnownTs = t;
  }
  final trailingGap = endSec - 1 - prevKnownTs;
  if (trailingGap > maxGap) maxGap = trailingGap;
  if (tailKnown * 100 < tailSec * kMinBandTailCoveragePct) return null;
  if (maxGap > kMaxBandTailGapSec) return null;
  if (stillFrom == null || endSec - stillFrom <= kMaxBandTailStillSec) {
    return newEnd;
  }

  // The window ends inside a STILL run: read on for how the band resolved it.
  // Unresolved (end of record, or a hole) is not evidence of waking.
  for (var k = first; k < tsSec.length; k++) {
    final t = tsSec[k];
    if (t < endSec || !known(bandState[k])) continue;
    if (t - prevKnownTs - 1 > kMaxBandTailGapSec) return null;
    prevKnownTs = t;
    if (bandState[k] == kBandStateStill) continue;
    final wokeUp = bandState[k] != kBandStateSleep;
    return wokeUp && t - stillFrom <= kMaxBandTailStillRunSec ? newEnd : null;
  }
  return null;
}

/// Seconds at the start of the night the wearer spent awake, or null.
///
/// Counts only the opening stretch the band calls WAKE. It ends at the first
/// SLEEP or UP, or once STILL adds up to more than [kMaxBandTailStillSec]: a
/// still wearer may already be asleep, so that part keeps its stages. The last
/// [kBandOnsetLagSec] are given back for the band's lag. Refused when the band
/// reports under [kMinBandSleepSec] of SLEEP in the night (it was not following
/// it), or when the stretch itself is under [kMinBandTailCoveragePct] seen or has
/// a hole over [kMaxBandTailGapSec]. The rest of the night's coverage is not
/// checked. No floor on what remains: edge keeps the longer of two passes over
/// the same night, so total sleep should not drop as the night grows. The one
/// drop left is when SLEEP first reaches [kMinBandSleepSec].
///
/// [tsSec] ascending, 1:1 with [bandState]; a state outside 0..3 is ABSENT.
int? bandAwakeLeadSec({
  required int startSec,
  required int endSec,
  required List<int> tsSec,
  required List<int> bandState,
}) {
  if (endSec <= startSec || tsSec.length != bandState.length) return null;
  var known = 0, still = 0, slept = 0, maxGap = 0;
  var prevKnownTs = startSec - 1;
  int? lastWake;
  var knownAtWake = 0, gapAtWake = 0;
  int? lastSleep;
  var leadOver = false;
  for (var k = lowerBoundInt(tsSec, startSec);
      k < tsSec.length && tsSec[k] < endSec;
      k++) {
    final t = tsSec[k], s = bandState[k];
    if (s < 0 || s > 3) continue;
    if (s == kBandStateSleep) {
      if (t != lastSleep) slept++;
      lastSleep = t;
      leadOver = true;
      continue;
    }
    if (leadOver) continue;
    // Before the duplicate check: UP ends it even when it shares its second.
    if (s != kBandStateWake && s != kBandStateStill) {
      leadOver = true;
      continue;
    }
    if (t == prevKnownTs) continue;
    known++;
    maxGap = math.max(maxGap, t - prevKnownTs - 1);
    prevKnownTs = t;
    if (s == kBandStateWake) {
      lastWake = t;
      knownAtWake = known;
      gapAtWake = maxGap;
    } else if (++still > kMaxBandTailStillSec) {
      leadOver = true;
    }
  }
  if (slept < kMinBandSleepSec || lastWake == null) return null;
  final leadSec = lastWake + 1 - startSec;
  if (knownAtWake * 100 < leadSec * kMinBandTailCoveragePct) return null;
  if (gapAtWake > kMaxBandTailGapSec) return null;
  final awakeSec = leadSec - kBandOnsetLagSec;
  return awakeSec < kMinBandOffsetTrimSec ? null : awakeSec;
}
