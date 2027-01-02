// WELLNESS: everything the cycle screen needs for one day.
//
// Pure and deterministic. Her logged dates always win: a prediction never
// changes, hides or fills in a day she told us about. It says when the next
// period is likely (a range, never one day) and when she is likely fertile
// (Wilcox et al. 1995, N Engl J Med: the six days ending on ovulation). It is
// not contraception and not a diagnosis, and it never says what a late period
// could mean: from the first late day on, nothing read off her body comes out.
//
// Days are whole calendar days, see [cycleDayOf]. The app stores a [CycleLog];
// each change returns a new one.

import 'dart:math' as math;

import '../util.dart';
import 'cycle_rise.dart';

/// Whole days since 1970-01-01 for a local `YYYY-MM-DD` label, and back.
int cycleDayOf(String label) =>
    DateTime.parse('${label}T00:00:00Z').millisecondsSinceEpoch ~/ 86400000;
String cycleDayLabel(int day) =>
    DateTime.fromMillisecondsSinceEpoch(day * 86400000, isUtc: true)
        .toIso8601String()
        .substring(0, 10);

/// What applies to her. [none]: pregnant, just had a baby or not having
/// periods; nothing is predicted. Only [natural] has fertile days.
enum CycleMode { natural, hormonal, none, unsaid }

/// The question to put to her today.
enum CycleAsk { started, over }

enum CycleDayKind { none, period, expected, fertile }

typedef CycleRange = ({int first, int last});

/// Two weeks late with no answer: stop counting, stop asking.
const int cycleLostAfterDays = 14;

/// A period nobody ended closes itself this long after the last thing she said.
const int cycleClosesAfterDays = 3;

/// Lengths outside this are a missed or doubled entry, not a cycle.
const int cycleShortestDays = 15, cycleLongestDays = 90;

class CyclePeriod {
  const CyclePeriod(this.start, this.end,
      {this.guessedEnd = false, this.afterGap = false});
  final int start;

  /// Last day of bleeding, null while it goes on.
  final int? end;

  /// She never said when it ended: the days after her last entry are a guess.
  final bool guessedEnd;

  /// A pause or a missed period came before it, so no length is counted.
  final bool afterGap;
}

class CycleLog {
  const CycleLog({
    this.periods = const [],
    this.bleeding = const {},
    this.mode = CycleMode.natural,
    this.tests = const {},
    this.modeBefore = CycleMode.natural,
    this.pausedOn,
    this.closedByPause = false,
    this.waitingAfterPause = false,
    this.notYetOn,
    this.stillGoingOn,
    this.tellFertile = false,
    this.toldFertileIn,
  });

  /// Oldest first.
  final List<CyclePeriod> periods;

  /// What she said about the bleeding, per day, in the app's own words.
  final Map<int, String> bleeding;
  final CycleMode mode;

  /// Days of positive ovulation tests.
  final Set<int> tests;

  // Pausing: what she used before, since when, whether the pause closed an
  // open period, and whether a first period is still awaited after it.
  final CycleMode modeBefore;
  final int? pausedOn;
  final bool closedByPause, waitingAfterPause;

  /// Last day she answered "not yet" / "still going".
  final int? notYetOn, stillGoingOn;

  /// She wants to hear about fertile days; start of the cycle she was told in.
  final bool tellFertile;
  final int? toldFertileIn;

  CycleLog copyWith({
    List<CyclePeriod>? periods,
    Map<int, String>? bleeding,
    CycleMode? mode,
    Set<int>? tests,
    CycleMode? modeBefore,
    int? pausedOn,
    bool? closedByPause,
    bool? waitingAfterPause,
    int? notYetOn,
    int? stillGoingOn,
    bool? tellFertile,
    int? toldFertileIn,
  }) =>
      CycleLog(
        periods: periods ?? this.periods,
        bleeding: bleeding ?? this.bleeding,
        mode: mode ?? this.mode,
        tests: tests ?? this.tests,
        modeBefore: modeBefore ?? this.modeBefore,
        pausedOn: pausedOn ?? this.pausedOn,
        closedByPause: closedByPause ?? this.closedByPause,
        waitingAfterPause: waitingAfterPause ?? this.waitingAfterPause,
        notYetOn: notYetOn ?? this.notYetOn,
        stillGoingOn: stillGoingOn ?? this.stillGoingOn,
        tellFertile: tellFertile ?? this.tellFertile,
        toldFertileIn: toldFertileIn ?? this.toldFertileIn,
      );

  /// Usual bleeding length in days: the middle of her last six she ended
  /// herself, 5 before there is one, never more than the 8 that are ordinary
  /// (FIGO; Munro et al. 2018). One a pause cut short does not count.
  int get usualBleeding {
    final ended = [
      for (final p in periods)
        if (p.end != null && !p.guessedEnd && p.end != pausedOn)
          p.end! - p.start + 1.0
    ];
    if (ended.isEmpty) return 5;
    final m = median(ended.sublist(math.max(0, ended.length - 6)))!;
    return m.round().clamp(2, 8);
  }

  CyclePeriod? periodOn(int day, int today) {
    for (final p in periods) {
      if (day >= p.start && day <= (p.end ?? today)) return p;
    }
    return null;
  }

  int _lastTold(CyclePeriod p, int today) => bleeding.keys
      .where((d) => d >= p.start && d <= (p.end ?? today))
      .fold(p.start, math.max);

  /// A day shown as bleeding that she never confirmed.
  bool isGuess(int day, int today) {
    final p = periodOn(day, today);
    return p != null && p.guessedEnd && day > _lastTold(p, today);
  }

  /// Sorted, nothing from the future, and periods nobody ended closed.
  CycleLog settled(int today) {
    final ps = [
      for (final p in periods)
        if (p.start <= today) p
    ]..sort((a, b) => a.start.compareTo(b.start));
    final out = <CyclePeriod>[];
    final usual = copyWith(periods: ps).usualBleeding;
    for (var i = 0; i < ps.length; i++) {
      final p = ps[i];
      if (out.isNotEmpty && p.start <= (out.last.end ?? p.start - 1)) continue;
      final next = i + 1 < ps.length ? ps[i + 1].start : null;
      if (p.end != null && p.end! >= p.start) {
        // Her next start always counts: an end never runs over it.
        final end = [
          p.end!,
          today,
          if (next != null && next > p.start) next - 1,
        ].reduce(math.min);
        out.add(end == p.end
            ? p
            : CyclePeriod(p.start, end,
                guessedEnd: p.guessedEnd, afterGap: p.afterGap));
        continue;
      }
      var end = math.max(p.start + usual - 1, _lastTold(p, next ?? today));
      if (next == null) end = math.max(end, stillGoingOn ?? 0);
      if (next != null) end = math.min(end, next - 1);
      final close = next != null || today - end > cycleClosesAfterDays;
      if (next != null && end < p.start) continue; // the same day twice
      out.add(CyclePeriod(p.start, close ? end : null,
          guessedEnd: close, afterGap: p.afterGap));
    }
    return copyWith(periods: out);
  }

  // ── may she? ──

  /// A period may start here: not in the future, not inside one, and not
  /// within 9 days after one.
  bool canStart(int day, int today) =>
      day <= today &&
      periodOn(day, today) == null &&
      !periods.any((p) => day > p.start && day - (p.end ?? today) < 10);

  /// Bleeding again up to 3 days after a period: the same one, still going.
  bool canExtend(int day, int today) =>
      day <= today &&
      periodOn(day, today) == null &&
      periods.any((p) => p.end != null && day > p.end! && day - p.end! <= 3);

  // ── what she tells us ──

  CycleLog _swap(CyclePeriod old, CyclePeriod? now) => copyWith(periods: [
        for (final p in periods)
          if (!identical(p, old)) p else if (now != null) now
      ]);

  /// [view] is the day's [CycleView]: it knows whether a period was missed.
  CycleLog start(int day, CycleView view) {
    final today = view.today;
    if (periods.any((p) => p.start == day)) return this;
    for (final p in periods) {
      // The same period, really a few days earlier: moved, not added.
      if (p.start > day && p.start - day < 10) {
        return _swap(
            p,
            CyclePeriod(day, p.end,
                guessedEnd: p.guessedEnd, afterGap: p.afterGap));
      }
    }
    final newest = periods.isEmpty || day > periods.last.start;
    final missed = view.lost && day > view.next!.last + cycleLostAfterDays;
    final gap = newest && periods.isNotEmpty && (waitingAfterPause || missed);
    final open = newest && today - day < usualBleeding + cycleClosesAfterDays;
    final added = CyclePeriod(day, open ? null : day + usualBleeding - 1,
        guessedEnd: !open, afterGap: gap);
    return copyWith(
        periods: [...periods, added]
          ..sort((a, b) => a.start.compareTo(b.start)),
        waitingAfterPause: newest ? false : null);
  }

  CycleLog endOn(int day, int today) {
    final p = periodOn(day, today);
    return p == null
        ? this
        : _swap(p, CyclePeriod(p.start, day, afterGap: p.afterGap));
  }

  CycleLog extendTo(int day) {
    for (final p in periods) {
      if (p.end != null && day > p.end! && day - p.end! <= 3) {
        return _swap(p, CyclePeriod(p.start, day, afterGap: p.afterGap));
      }
    }
    return this;
  }

  /// "It is not over after all", up to 3 days after it ended.
  CycleLog reopen(int today) => periods.isEmpty ||
          today - (periods.last.end ?? today) > cycleClosesAfterDays
      ? this
      : _swap(
              periods.last,
              CyclePeriod(periods.last.start, null,
                  afterGap: periods.last.afterGap))
          .copyWith(stillGoingOn: today);

  /// Takes a day away: the first or last of a period, or a guessed one and the
  /// guesses after it.
  CycleLog remove(int day, int today) {
    final p = periodOn(day, today);
    if (p == null ||
        day != p.start && day != (p.end ?? today) && !isGuess(day, today)) {
      return this;
    }
    final log = copyWith(bleeding: {...bleeding}..remove(day));
    if (p.start == (p.end ?? today)) {
      return log._swap(p, null).copyWith(
          waitingAfterPause:
              p.afterGap && identical(p, periods.last) ? true : null);
    }
    return log._swap(
        p,
        day == p.start
            ? CyclePeriod(day + 1, p.end,
                guessedEnd: p.guessedEnd, afterGap: p.afterGap)
            : CyclePeriod(p.start, day - 1, afterGap: p.afterGap));
  }

  CycleLog bled(int day, String how) =>
      copyWith(bleeding: {...bleeding, day: how});
  CycleLog notYet(int today) => copyWith(notYetOn: today);
  CycleLog stillGoing(int today) => copyWith(stillGoingOn: today);
  CycleLog toldFertile() => periods.isEmpty
      ? this
      : copyWith(toldFertileIn: periods.last.start);

  /// [CycleMode.none] pauses everything. It closes an open period, and opens
  /// it again if she changes back within 3 days; after longer, nothing is
  /// expected until a period is logged.
  CycleLog withMode(CycleMode to, int today) {
    if (to == mode) return this;
    final last = periods.isEmpty ? null : periods.last;
    if (to == CycleMode.none) {
      final open = last != null && last.end == null;
      final log = open
          ? _swap(last, CyclePeriod(last.start, today, afterGap: last.afterGap))
          : this;
      return log.copyWith(
          mode: to, modeBefore: mode, pausedOn: today, closedByPause: open);
    }
    if (mode != CycleMode.none) return copyWith(mode: to);
    final again = closedByPause && last?.end != null && today - last!.end! <= 3;
    final log = again
        ? _swap(last, CyclePeriod(last.start, null, afterGap: last.afterGap))
        : this;
    return log.copyWith(
        mode: to,
        closedByPause: false,
        waitingAfterPause:
            periods.isNotEmpty && today - (pausedOn ?? today) > 3 ? true : null);
  }
}

/// Nightly values keyed by the day she woke up. One unit per map.
typedef CycleNights = Map<CycleSignal, Map<int, double>>;

class CycleView {
  CycleView._(this.log, this.today, this.next, this.ovulation, this._fertile,
      this.daysLate, this.lost);

  factory CycleView(CycleLog raw, int today, {CycleNights nights = const {}}) {
    final log = raw.settled(today), ps = log.periods, n = ps.length;
    final mode = log.mode == CycleMode.none ? log.modeBefore : log.mode;
    final natural = mode == CycleMode.natural;
    final lengths = <int>[], ovulated = <(int, int)>[];
    final fertile = <CycleRange?>[];

    List<List<double>> seen(int start, int day) => [
          for (final MapEntry(key: signal, value: v) in nights.entries)
            cycleRiseEvidence(
                [for (var d = -_lead; d < day; d++) v[start + d]], signal,
                lead: _lead)
        ];
    List<double>? test(int start, int day) {
      // First day of the latest run of positives.
      final t = [
        for (final d in log.tests)
          if (d >= start && d < start + day) d
      ]..sort();
      if (t.isEmpty) return null;
      var i = t.length - 1;
      while (i > 0 && t[i] - t[i - 1] <= 2) {
        i--;
      }
      return cycleTestEvidence(t[i] - start + 1);
    }

    CycleRange days(int start, (int, int) ovulation) => (
          first: math.max(start, start + ovulation.$1 - 1 - 5),
          last: start + ovulation.$2 - 1
        );

    for (var i = 0; i + 1 < n; i++) {
      final s = ps[i].start, length = ps[i + 1].start - s;
      fertile.add(null);
      if (ps[i + 1].afterGap ||
          length < cycleShortestDays ||
          length > cycleLongestDays) {
        continue;
      }
      if (natural) {
        final b = CycleBelief(lengths, ovulated, seen(s, length),
            test: test(s, length));
        final was = b.on(length);
        fertile.last = days(
            s,
            b.ovulationRange(
                known: lengths.isNotEmpty, next: length + 1));
        if (was.confirmed) ovulated.add((was.ovulation, length));
      }
      lengths.add(length);
    }

    final blind = log.mode == CycleMode.none || log.waitingAfterPause;
    if (n == 0 || blind) {
      return CycleView._(log, today, null, null, [...fertile, null], 0, false);
    }

    final s = ps.last.start, day = today - s + 1, known = lengths.isNotEmpty;
    final reads = natural && (nights.isNotEmpty || log.tests.isNotEmpty);
    // Evening by evening. The first late one settles the range, so nothing her
    // body does after that can move it. A confirmed ovulation stays confirmed
    // for the rest of the cycle, as the latest evening that showed it had it,
    // until a positive test on a later day says it was not that one.
    (int, int)? settled;
    ({int day, bool confirmed, (int, int) range})? shown, now;
    for (var t = reads ? math.min(day, _firstEvening) : day; t <= day; t++) {
      if (settled != null && t > settled.$2) break;
      final b = CycleBelief(lengths, ovulated, reads ? seen(s, t) : const [],
          test: reads ? test(s, t) : null);
      settled = b.nextRange(known: known);
      if (t > settled.$2) break;
      final e = b.on(t);
      now = (
        day: e.ovulation,
        confirmed: e.confirmed,
        range: b.ovulationRange(known: known)
      );
      if (shown != null &&
          log.tests.contains(s + t - 1) &&
          shown.day < t - 1) {
        shown = null;
      }
      if (e.confirmed) shown = now;
    }
    final range = settled!;
    final late = math.max(0, day - range.$2), lost = late > cycleLostAfterDays;
    now = natural && late == 0 ? shown ?? now : null;
    return CycleView._(
        log,
        today,
        (first: s + range.$1 - 1, last: s + range.$2 - 1),
        now == null
            ? null
            : (day: s + now.day - 1, confirmed: now.confirmed),
        [...fertile, now == null ? null : days(s, now.range)],
        lost ? 0 : late,
        lost);
  }

  /// Nights before day 1 handed over, and the first evening anything can be
  /// confirmed.
  static const int _lead = 10, _firstEvening = 10;

  /// The log as it stands today, with periods nobody ended closed.
  final CycleLog log;
  final int today;

  /// Likely first day of the next period. Null when none can be expected.
  final CycleRange? next;

  /// This cycle's ovulation day; [confirmed] once her nights show it. Null
  /// unless [CycleMode.natural], and null while late.
  final ({int day, bool confirmed})? ovulation;
  final List<CycleRange?> _fertile;

  /// Days past the last likely one. 0 again once [lost]: two weeks, no answer.
  final int daysLate;
  final bool lost;

  /// Likely fertile days of this cycle.
  CycleRange? get fertile => _fertile.last;

  CycleAsk? get ask {
    if (log.periods.isEmpty) return null;
    final p = log.periods.last;
    if (p.end == null) {
      return today - p.start + 1 >= log.usualBleeding &&
              log.stillGoingOn != today
          ? CycleAsk.over
          : null;
    }
    return next != null &&
            !lost &&
            today >= next!.first &&
            log.notYetOn != today
        ? CycleAsk.started
        : null;
  }

  CycleDayKind kindOf(int day) {
    if (log.periodOn(day, today) != null) return CycleDayKind.period;
    final ps = log.periods, i = ps.lastIndexWhere((p) => p.start <= day);
    if (i < 0) return CycleDayKind.none;
    if (i == ps.length - 1 && next != null) {
      final p = ps[i];
      if (p.end == null && day > today && day < p.start + log.usualBleeding ||
          day >= next!.first && day <= next!.last) {
        return CycleDayKind.expected;
      }
    }
    final f = _fertile[i];
    return f != null && day >= f.first && day <= f.last
        ? CycleDayKind.fertile
        : CycleDayKind.none;
  }

  /// Fertile days worth telling her about today: only if she asked for it and
  /// once per cycle. A corrected start date (under 10 days) is the same cycle.
  CycleRange? get fertileNotice {
    final told = log.toldFertileIn;
    if (!log.tellFertile ||
        ask != null ||
        kindOf(today) != CycleDayKind.fertile ||
        told != null && (told - log.periods.last.start).abs() < 10) {
      return null;
    }
    var first = today, last = today;
    while (kindOf(first - 1) == CycleDayKind.fertile) {
      first--;
    }
    while (kindOf(last + 1) == CycleDayKind.fertile) {
      last++;
    }
    return (first: first, last: last);
  }
}
