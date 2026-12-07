import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

void main() {
  test('nothing logged: nothing is luteal', () {
    expect(lutealFlags(['2026-01-10', '2026-01-20'], []), [false, false]);
  });

  test('second half of a closed 28-day cycle counts, first half does not', () {
    final flags = lutealFlags(
        ['2026-01-02', '2026-01-14', '2026-01-15', '2026-01-28'],
        ['2026-01-01', '2026-01-29']);
    expect(flags, [false, false, true, true]);
  });

  test('before the first logged start counts for nothing', () {
    expect(lutealFlags(['2025-12-20'], ['2026-01-01', '2026-01-29']), [false]);
  });

  test('an open cycle uses her median gap, and a stale log stops counting', () {
    final starts = ['2026-01-01', '2026-01-29', '2026-02-26'];
    // open cycle from 02-26, median gap 28: 13 days in is not luteal, 14 is,
    // and 48 days in (past 1.5 cycles) is a lapse in logging
    expect(lutealFlags(['2026-03-11', '2026-03-12', '2026-04-15'], starts),
        [false, true, false]);
  });

  test('a gap over the cycle cap is a missed log, not a luteal phase', () {
    expect(
        lutealFlags(['2026-11-10'], ['2026-09-01', '2026-09-29', '2026-12-22']),
        [false]);
  });

  test('a closed cycle of exactly the cap still counts', () {
    // 01-01 to 03-02 is 60 days: second half starts at day 30
    expect(
        lutealFlags(['2026-01-20', '2026-02-15'], ['2026-01-01', '2026-03-02']),
        [false, true]);
  });

  test('one logged start has no length to count with', () {
    expect(lutealFlags(['2026-02-20'], ['2026-01-01']), [false]);
  });

  test('one completed cycle is enough to give the open cycle a length', () {
    // starts 01-01 and 01-29: one 28-day gap, open cycle from 01-29
    expect(lutealFlags(['2026-02-11', '2026-02-12'], ['2026-01-01', '2026-01-29']),
        [false, true]);
  });
}
