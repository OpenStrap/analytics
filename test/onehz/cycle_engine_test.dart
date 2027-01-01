// The cycle screen's rules: asking, "not yet", late, two weeks without an
// answer, periods nobody ended, pauses and gaps. All dates are invented.
// Day numbers are small on purpose: the last period of [her] starts on day 2.
import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

/// Six periods of 5 days, cycles of 29, 26, 31, 28 and 29 days.
CycleLog her({int? end = 6, CycleMode mode = CycleMode.natural}) => CycleLog(
      periods: [
        for (final s in [-141, -112, -86, -55, -27]) CyclePeriod(s, s + 4),
        CyclePeriod(2, end),
      ],
      mode: mode,
    );

List<int> days(CycleView v, CycleDayKind k, [int from = -20, int to = 90]) => [
      for (var d = from; d <= to; d++)
        if (v.kindOf(d) == k) d
    ];
List<int> span(CycleRange? r) =>
    r == null ? [] : [for (var d = r.first; d <= r.last; d++) d];

/// Nights that rise after [ovulation] in the cycle that starts on [start].
CycleNights nights(int start, int last, int ovulation, {int seed = 1}) {
  final g = math.Random(seed);
  double e() => g.nextDouble() + g.nextDouble() + g.nextDouble() - 1.5;
  Map<int, double> row(double level, double rise, double noise, double ramp) =>
      {
        for (var d = start; d <= last; d++)
          d: level +
              rise * ((d - ovulation) / ramp).clamp(0, 1) +
              noise * e()
      };
  return {
    CycleSignal.celsius: row(35.8, .35, .1, 2),
    CycleSignal.breathing: row(15, .4, .2, 2),
    CycleSignal.heartRate: row(58, 2.5, 1, 6),
  };
}

void main() {
  const period = CycleDayKind.period, expected = CycleDayKind.expected;
  const fertile = CycleDayKind.fertile;
  final due = CycleView(her(), 22).next!;

  test('day numbers and labels go both ways', () {
    expect(cycleDayOf('1970-01-02'), 1);
    expect(cycleDayLabel(cycleDayOf('2027-03-28')), '2027-03-28');
  });

  test('a quiet day: a range, fertile days before it, nothing to ask', () {
    final v = CycleView(her(), 22);
    expect(due.first, lessThanOrEqualTo(31)); // 29 days after the last one
    expect(due.last, greaterThanOrEqualTo(31));
    expect(days(v, expected), span(due));
    expect(days(v, fertile, 7), span(v.fertile));
    expect(v.fertile!.last, lessThan(due.first));
    expect(v.fertile!.last - v.fertile!.first, greaterThanOrEqualTo(6));
    expect(v.ask, isNull);
    expect(v.ovulation!.confirmed, isFalse);
  });

  test('asks from the first likely day, and "not yet" holds for the day', () {
    expect(CycleView(her(), due.first - 1).ask, isNull);
    expect(CycleView(her(), due.first).ask, CycleAsk.started);
    final log = her().notYet(due.first);
    expect(CycleView(log, due.first).ask, isNull);
    expect(CycleView(log, due.first + 1).ask, CycleAsk.started);
  });

  test('late: counts from the last likely day, no fertile days, no body', () {
    final v = CycleView(her(), due.last + 3);
    expect(v.daysLate, 3);
    expect(v.ovulation, isNull);
    expect(v.fertile, isNull);
    expect(days(v, fertile, 7), isEmpty);
    expect(days(v, fertile, -20, 0), isNotEmpty); // earlier cycles keep theirs
    final log = v.log.start(due.last + 1, v);
    expect(log.periods.last.end, isNull);
    final w = CycleView(log, due.last + 3);
    expect(w.daysLate, 0);
    expect(w.kindOf(due.last + 3), period);
    expect(w.kindOf(due.last + 4), expected);
  });

  test('late: nights after the last likely day change nothing at all', () {
    final body = nights(2, 60, 16), v0 = CycleView(her(), 24, nights: body);
    final end = v0.next!.last;
    for (var t = end + 1; t <= end + 20; t++) {
      final cut = <CycleSignal, Map<int, double>>{
        for (final e in body.entries)
          e.key: {
            for (final n in e.value.entries)
              if (n.key <= end) n.key: n.value
          }
      };
      final wild = <CycleSignal, Map<int, double>>{
        for (final e in cut.entries)
          e.key: {...e.value, for (var d = end + 2; d <= t; d++) d: 41.0}
      };
      final a = CycleView(her(), t, nights: wild);
      final b = CycleView(her(), t, nights: cut);
      expect((a.next, a.daysLate, a.lost, a.ovulation, a.fertile),
          (b.next, b.daysLate, b.lost, null, null));
    }
  });

  test('over? is asked from her usual last day, "still going" holds a day', () {
    expect(CycleView(her(end: null), 5).ask, isNull);
    expect(CycleView(her(end: null), 6).ask, CycleAsk.over);
    final log = her(end: null).stillGoing(6);
    expect(CycleView(log, 6).ask, isNull);
    expect(CycleView(log, 7).ask, CycleAsk.over);
  });

  test('ending, extending and taking days away', () {
    var log = her(end: null).endOn(6, 6);
    expect(log.periods.last.end, 6);
    log = log.remove(6, 6);
    expect(log.periods.last.end, 5);
    log = log.remove(2, 6);
    expect(log.periods.last.start, 3);
    log = her();
    expect(log.canStart(10, 22), isFalse);
    expect(log.canExtend(7, 22), isTrue);
    expect(log.canExtend(10, 22), isFalse);
    log = log.extendTo(7);
    expect(log.periods.last.end, 7);
    expect(log.canStart(23, 22), isFalse);
    expect(log.canStart(22, 22), isTrue);
    log = her().reopen(8);
    expect(log.periods.last.end, isNull);
    expect(CycleView(log, 8).ask, isNull);
  });

  test('a start a little earlier moves the period, it does not add one', () {
    final log = her().start(1, CycleView(her(), 22));
    expect(log.periods.length, 6);
    expect(log.periods.last.start, 1);
  });

  test('her date wins over the range, today or long ago', () {
    var log = her().start(22, CycleView(her(), 22));
    expect(CycleView(log, 22).kindOf(22), period);
    log = her().start(29, CycleView(her(), 40));
    expect(log.periods.last.end, 33); // long ago: a whole usual period
    expect(log.periods.last.afterGap, isFalse);
    expect(log.isGuess(30, 40), isTrue);
    expect(log.isGuess(29, 40), isFalse);
  });

  test('usual bleeding is the middle of what she ended herself', () {
    expect(const CycleLog().usualBleeding, 5);
    expect(
        const CycleLog(periods: [
          CyclePeriod(0, 3),
          CyclePeriod(30, 33),
          CyclePeriod(60, 69, guessedEnd: true)
        ]).usualBleeding,
        4);
  });

  test('hormonal and unsaid: next period only, whatever the nights say', () {
    for (final m in [CycleMode.hormonal, CycleMode.unsaid]) {
      final v = CycleView(her(mode: m).copyWith(tests: {14}), 27,
          nights: nights(2, 27, 20));
      expect(v.next, due);
      expect(v.ovulation, isNull);
      expect(v.fertile, isNull);
      expect(days(v, fertile), isEmpty);
    }
  });

  test('no periods: nothing predicted, nothing asked, never late', () {
    final v = CycleView(her(mode: CycleMode.none), 36, nights: nights(2, 36, 16));
    expect((v.next, v.ovulation, v.fertile, v.ask, v.daysLate),
        (null, null, null, null, 0));
    expect(days(v, expected), isEmpty);
    expect(days(v, fertile, 2), isEmpty);
  });

  test('fertile notice: only if wanted, once a cycle, not when busy', () {
    final f = CycleView(her(), 9).fertile!, on = her().copyWith(tellFertile: true);
    CycleRange? notice(CycleLog l, int t) => CycleView(l, t).fertileNotice;
    expect(notice(her(), f.first), isNull);
    expect(notice(on, f.first), f);
    expect(notice(on, f.last), f);
    for (final t in [f.first - 1, f.last + 1, due.first, due.last + 3]) {
      expect(notice(on, t), isNull);
    }
    for (final m in [CycleMode.hormonal, CycleMode.none, CycleMode.unsaid]) {
      expect(notice(on.copyWith(mode: m), f.first), isNull);
    }
    final told = on.toldFertile();
    expect(notice(told, f.first + 1), isNull);
    final moved = told.start(1, CycleView(told, f.first + 1));
    expect(notice(moved, f.first + 1), isNull); // start corrected: still told
    final next = moved.start(30, CycleView(moved, 30)).endOn(30, 30);
    final g = CycleView(next, 31).fertile!;
    expect(notice(next, g.first + 2), isNotNull);
  });

  test('a short pause gives the open period back, a long one leaves a gap', () {
    var log = her(end: null).withMode(CycleMode.none, 3);
    expect(log.periods.last.end, 3);
    expect(CycleView(log, 3).ask, isNull);
    expect(log.withMode(CycleMode.natural, 3).periods.last.end, isNull);

    final before = days(CycleView(her(), 20), fertile, -25, 1);
    log = her().withMode(CycleMode.none, 20);
    expect(days(CycleView(log, 50), fertile, -25, 1), before);
    log = log.withMode(CycleMode.natural, 50);
    var v = CycleView(log, 50);
    expect((v.daysLate, v.ask, v.next), (0, null, null));
    expect(days(v, fertile, 7), isEmpty);
    log = log.start(50, v);
    v = CycleView(log, 50);
    expect(days(v, fertile, 7, 50), isEmpty);
    expect(v.next!.first - 50, due.first - 2); // the gap is not a length
    expect(days(v, fertile, 51), isNotEmpty);
    log = log.remove(50, 50); // wrong tap: back to waiting
    expect(CycleView(log, 50).next, isNull);
  });

  test('hormonal, paused, then back: hormonal again', () {
    final log = her()
        .withMode(CycleMode.hormonal, 22)
        .withMode(CycleMode.none, 22);
    expect(log.modeBefore, CycleMode.hormonal);
  });

  test('two weeks with no answer: stops counting and asking', () {
    var v = CycleView(her(), due.last + 14);
    expect((v.daysLate, v.ask), (14, CycleAsk.started));
    final t = due.last + 15;
    v = CycleView(her(), t);
    expect((v.lost, v.daysLate, v.ask), (true, 0, null));
    expect(days(v, expected, 1), span(due));
    expect(days(v, fertile, 7), isEmpty);
    final w = CycleView(her().start(t, v), t);
    expect(w.log.periods.last.afterGap, isTrue);
    expect(w.next!.first - t, due.first - 2); // the missed one is not counted
    expect(days(w, fertile, 7, t), isEmpty);
  });

  test('never ended: closes at her usual length, the rest is a guess', () {
    final log = her(end: null).bled(2, 'heavy').bled(3, 'medium');
    expect(log.settled(9).periods.last.end, isNull);
    final c = log.settled(10);
    expect(c.periods.last.end, 6);
    expect([for (var d = 2; d <= 6; d++) c.isGuess(d, 10)],
        [false, false, true, true, true]);
    final cut = c.remove(5, 10);
    expect(cut.periods.last.end, 4);
    expect(cut.isGuess(4, 10), isFalse);
    final still = log.stillGoing(9);
    expect(still.settled(12).periods.last.end, isNull);
    expect(still.settled(13).periods.last.end, 9);
  });

  test('bare start dates, doubles and the future are put in order', () {
    const log = CycleLog(periods: [
      CyclePeriod(60, null),
      CyclePeriod(2, null),
      CyclePeriod(2, null),
      CyclePeriod(31, null),
      CyclePeriod(900, null),
    ]);
    final v = CycleView(log, 75);
    expect([for (final p in v.log.periods) (p.start, p.end)],
        [(2, 6), (31, 35), (60, 64)]);
    expect(v.next, isNotNull);
  });

  test('nothing logged, or one period: no crash, and a wide first guess', () {
    final v = CycleView(const CycleLog(), 10, nights: nights(-20, 10, 0));
    expect((v.next, v.ask, v.kindOf(10)), (null, null, CycleDayKind.none));
    final w = CycleView(const CycleLog(periods: [CyclePeriod(1, 5)]), 10);
    expect(span(w.next).length, greaterThan(span(due).length));
  });

  test('the range widens with her own variation', () {
    CycleRange of(List<int> lengths) {
      var s = 0;
      final log = CycleLog(periods: [
        for (final n in [0, ...lengths]) CyclePeriod(s += n, s + 4)
      ]);
      return CycleView(log, s + 7).next!;
    }

    expect(span(of([24, 36, 27, 38, 25, 33])).length,
        greaterThan(span(of([29, 29, 30, 29, 29, 30])).length + 3));
  });

  test('nights confirm an ovulation after it happened, never before', () {
    final body = nights(2, 40, 20); // cycle day 19
    for (var t = 2; t <= 20; t++) {
      expect(CycleView(her(), t, nights: body).ovulation!.confirmed, isFalse);
    }
    final o = CycleView(her(), 30, nights: body).ovulation!;
    expect(o.confirmed, isTrue);
    expect((o.day - 20).abs(), lessThanOrEqualTo(2));
    // a later ovulation moves the next period later
    expect(CycleView(her(), 30, nights: body).next!.last, greaterThan(due.last));
  });

  test('a confirmation stays for the cycle, until a later test', () {
    // A rise that fades again: the last nights no longer show it.
    final body = nights(2, 30, 15);
    for (final row in body.values) {
      for (var d = 23; d <= 30; d++) {
        row[d] = row[d - 20]!;
      }
    }
    var seen = false;
    for (var t = 10; t <= 29; t++) {
      final o = CycleView(her(), t, nights: body).ovulation!;
      if (seen) expect(o.confirmed, isTrue, reason: 'day $t');
      seen |= o.confirmed;
    }
    expect(seen, isTrue);
    final tested = CycleView(her().copyWith(tests: {27}), 27, nights: body);
    expect(tested.ovulation!.confirmed, isFalse);
  });

  test('a positive test narrows the fertile days but confirms nothing', () {
    final v = CycleView(her().copyWith(tests: {18, 19}), 19);
    expect(v.ovulation!.day, closeTo(19, 1));
    expect(v.ovulation!.confirmed, isFalse);
    expect(span(v.fertile).length, lessThan(span(CycleView(her(), 19).fertile).length));
  });

  test('no looking ahead: nights and tests after today do not matter', () {
    final body = nights(2, 60, 18);
    for (var t = 3; t <= 40; t++) {
      final past = <CycleSignal, Map<int, double>>{
        for (final e in body.entries)
          e.key: {
            for (final n in e.value.entries)
              if (n.key <= t) n.key: n.value
          }
      };
      final a = CycleView(her().copyWith(tests: {17, 55}), t, nights: body);
      final b = CycleView(her().copyWith(tests: {if (t >= 17) 17}), t, nights: past);
      expect((a.next, a.fertile, a.ovulation, a.daysLate),
          (b.next, b.fertile, b.ovulation, b.daysLate));
    }
  });

  test('impossible, stuck or missing readings fall back to her dates', () {
    Map<int, double> all(double v) => {for (var d = -30; d <= 27; d++) d: v};
    final dates = CycleView(her(), 27);
    final bad = <CycleNights>[
      {for (final s in CycleSignal.values) s: all(double.nan)},
      {for (final s in CycleSignal.values) s: all(double.infinity)},
      {for (final s in CycleSignal.values) s: all(-5)},
      {CycleSignal.celsius: all(400), CycleSignal.heartRate: all(0)},
      {CycleSignal.counts: {...all(700), for (var d = 20; d < 28; d++) d: 720}},
      {CycleSignal.celsius: {for (var d = 20; d < 27; d++) d: 36.0}}, // 7 nights
      {for (final s in CycleSignal.values) s: const {}},
    ];
    for (final n in bad) {
      final v = CycleView(her(), 27, nights: n);
      expect((v.next, v.fertile, v.ovulation), (dates.next, dates.fertile, dates.ovulation));
    }
  });

  // Known limit: a strong climb in all three signals at once (0.6 C, 1.2
  // breaths and 6 beats over five weeks) still passes for a rise most times.
  test('a flat line never confirms; drift and loud noise rarely do', () {
    final g = math.Random(4);
    double e(double s) =>
        s * (g.nextDouble() + g.nextDouble() + g.nextDouble() - 1.5) * 2;
    bool any(List<double> drift, double noise) {
      const level = [36.0, 15.0, 60.0], size = [.6, 1.2, 6.0];
      const jitter = [.08, .3, 1.5];
      const kinds = [
        CycleSignal.celsius,
        CycleSignal.breathing,
        CycleSignal.heartRate
      ];
      final n = {
        for (var i = 0; i < 3; i++)
          kinds[i]: {
            for (var d = 2; d <= 36; d++)
              d: level[i] + size[i] * drift[i] * d / 35 + e(jitter[i] * noise)
          }
      };
      return [
        for (var t = 10; t <= 30; t++)
          CycleView(her(), t, nights: n).ovulation?.confirmed ?? false
      ].contains(true);
    }

    expect(any([0, 0, 0], 0), isFalse);
    var drift = 0, loud = 0;
    for (var k = 0; k < 60; k++) {
      if (any([for (var i = 0; i < 3; i++) g.nextDouble() * 2 - 1], 1)) drift++;
      if (any([0, 0, 0], 7)) loud++;
    }
    expect(drift, lessThanOrEqualTo(9)); // of 60
    expect(loud, lessThanOrEqualTo(9));
  });

  test('late: the first late evening cannot move the range it is late for', () {
    // Evening by evening, no range once passed may come back further out.
    for (var seed = 1; seed <= 12; seed++) {
      for (final o in [18, 21, 24, 27]) {
        final body = nights(-8, 60, o, seed: seed);
        for (var t = 12; t <= 45; t++) {
          final was = CycleView(her(), t - 1, nights: body).next!;
          if (t <= was.last) continue;
          final v = CycleView(her(), t, nights: body);
          expect(v.next, was, reason: 'seed $seed, ovulation $o, day $t');
          expect(v.daysLate, t - was.last);
          break;
        }
      }
    }
  });

  test('the same start given twice is one period', () {
    final v = CycleView(her(), 33);
    final once = v.log.start(33, v);
    expect(once.start(33, CycleView(once, 33)).periods.length,
        once.periods.length);
  });

  test('a later start is kept, an end running over it stops before it', () {
    final log = CycleLog(periods: const [
      CyclePeriod(1, 31),
      CyclePeriod(29, 33),
    ]).settled(40);
    expect([for (final p in log.periods) (p.start, p.end)], [(1, 28), (29, 33)]);
  });

  test('an end after today is today', () {
    final log = CycleLog(periods: const [CyclePeriod(1, 9)]).settled(4);
    expect(log.periods.single.end, 4);
    expect(log.periodOn(5, 4), isNull);
  });

  test('a period from the future does not change the usual length', () {
    final log = CycleLog(periods: const [
      CyclePeriod(1, 3),
      CyclePeriod(30, null),
      CyclePeriod(90, 97),
    ]);
    expect(log.settled(50).periods.last.end, 32);
  });

  test('a period over for longer than the pause between two cannot go on', () {
    final log = her();
    expect(log.reopen(9).periods.last.end, isNull);
    expect(log.reopen(10).periods.last.end, 6);
    expect(log.reopen(10).stillGoingOn, isNull);
  });

  test('a day she confirmed bleeding after cannot be taken out', () {
    final log = her().bled(4, 'light').bled(5, 'heavy');
    final same = log.remove(4, 22);
    expect(same.periods.last.end, 6);
    expect(same.bleeding, log.bleeding);
  });

  test('a period cut short by a pause says nothing about her usual length', () {
    final log = CycleLog(periods: const [CyclePeriod(1, 6), CyclePeriod(30, null)])
        .withMode(CycleMode.none, 31);
    expect(log.usualBleeding, 6);
    expect(log.withMode(CycleMode.natural, 40).usualBleeding, 6);
  });
}
