import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

final _fx = jsonDecode(
        File('test/fixtures/daytime_stress.json').readAsStringSync())
    as Map<String, dynamic>;

List<double> _doubles(Object? l) =>
    [for (final v in l as List) (v as num).toDouble()];

final List<List<DaytimeBeatBlock>> _days = [
  for (final d in _fx['days'] as List)
    [
      for (final b in d as List)
        DaytimeBeatBlock.fromJson(b as Map<String, dynamic>)
    ]
];

/// One simulated block with true RMSSD about [rmssd]. Each beat leans on the last
/// one, like real HRV: lags 2-4 vary about 2.3x lag 1. Independent beats don't,
/// and the formula rightly takes those for timing error.
List<DaytimeBeatBlock> _block(int start, double rmssd, int seed,
    {double rr = 800}) {
  final rng = math.Random(seed);
  double gauss() =>
      math.sqrt(-2 * math.log(1 - rng.nextDouble())) *
      math.cos(2 * math.pi * rng.nextDouble());
  const lean = 0.785;
  final sd = rmssd / math.sqrt(2 * (1 - lean));
  var x = sd * gauss();
  final v = <double>[], t = <double>[];
  for (var ms = start * 1000.0 + rr; ms < (start + 290) * 1000; ms += v.last) {
    x = lean * x + sd * math.sqrt(1 - lean * lean) * gauss();
    v.add(rr + x);
    t.add(ms);
  }
  return daytimeBeatBlocks(v, t);
}

List<DaytimeBeatBlock> _day(int day, double Function(int i) rmssd) => [
      for (var i = 0; i < 30; i++)
        ..._block(day * 86400 + 36000 + i * 300, rmssd(i), day * 100 + i)
    ];

double _usual(int i) => 40 * math.exp(0.3 * math.sin(i / 3));

void main() {
  test('beat sums match the reference', () {
    final b = _fx['beats'] as Map<String, dynamic>;
    final e = b['expect'] as Map<String, dynamic>;
    final got = daytimeBeatBlocks(_doubles(b['rr']), _doubles(b['ts'])).single;
    expect(got.sumSq1, closeTo(e['s1'] as num, 1e-6));
    expect(got.pairs1, e['n1']);
    expect(got.sumSq2, closeTo(e['s2'] as num, 1e-6));
    expect(got.pairs2, e['n2']);
    expect(got.meanRrMs, closeTo(e['rr'] as num, 1e-6));
  });

  test('readings match the reference', () {
    final got = daytimeStress(
            baselineDays: _days.sublist(0, _days.length - 1),
            today: _days.last)
        .value!;
    final want = (_fx['expect'] as List).cast<Map<String, dynamic>>();
    expect(got.length, want.length);
    for (var i = 0; i < got.length; i++) {
      expect(got[i].startSec, want[i]['t']);
      expect(got[i].level.index - 1, want[i]['level']);
      expect(got[i].rmssdMs, closeTo(want[i]['rmssd'] as num, 1e-3));
      expect(got[i].position, closeTo(want[i]['pos'] as num, 1e-4));
      expect(got[i].confidence, closeTo(want[i]['conf'] as num, 1e-4));
    }
  });

  final base = [for (var d = 0; d < 7; d++) _day(d, _usual)];

  test('low HRV reads stressed, high reads calm, usual reads steady', () {
    DaytimeStressLevel last(double rmssd) =>
        daytimeStress(baselineDays: base, today: _day(9, (_) => rmssd))
            .value!
            .last
            .level;
    expect(last(15), DaytimeStressLevel.stressed);
    expect(last(40), DaytimeStressLevel.steady);
    expect(last(100), DaytimeStressLevel.calm);
  });

  test('level always matches position, also when a person barely varies', () {
    final flat = [for (var d = 0; d < 7; d++) _day(d, (_) => 40)];
    final got = daytimeStress(baselineDays: flat, today: _day(9, (_) => 40)).value!;
    expect(got.length, 30);
    for (final r in got) {
      expect(
          r.level,
          r.position < -0.4
              ? DaytimeStressLevel.stressed
              : r.position > 0.4
                  ? DaytimeStressLevel.calm
                  : DaytimeStressLevel.steady);
    }
  });

  test('only broken up beats: the missing lags add no certainty', () {
    final got = daytimeStress(
      baselineDays: _days.sublist(0, _days.length - 1),
      today: [
        DaytimeBeatBlock(
            startSec: _days.last.first.startSec,
            sumSq1: 3600, pairs1: 9, sumSq2: 0, pairs2: 0, meanRrMs: 700)
      ],
    ).value!.single;
    expect(got.rmssdMs, closeTo(25.939424, 1e-3)); // was 21.870
  });

  test('a reading never changes when later blocks arrive', () {
    final day = _day(9, _usual);
    final all = daytimeStress(baselineDays: base, today: day).value!;
    final early =
        daytimeStress(baselineDays: base, today: day.sublist(0, 12)).value!;
    expect(early.length, 12);
    for (var i = 0; i < early.length; i++) {
      expect(early[i].toJson(), all[i].toJson());
    }
  });

  test('abstains below seven days and on a day with no beats', () {
    final short = daytimeStress(
        baselineDays: base.sublist(0, 6), today: _day(9, _usual));
    expect(short.value, isNull);
    expect(short.note, 'need_baseline:have=6,need=7');
    final empty = daytimeStress(baselineDays: base, today: const []);
    expect(empty.value, isNull);
    expect(empty.confidence, 0);
  });

  test('beats across a gap are not paired', () {
    final b = daytimeBeatBlocks(
        [800, 810, 800, 790], [1000, 1810, 60000, 60790]).single;
    expect(b.pairs1, 2);
    expect(b.pairs2, 0);
    expect(b.sumSq1, 200);
  });

  test('blocks survive a json round trip', () {
    const json = {'t': 300, 's1': 10.5, 'n1': 9, 's2': 20.5, 'n2': 8, 'rr': 800.25};
    final b = DaytimeBeatBlock.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>);
    expect([b.startSec, b.sumSq1, b.pairs1, b.sumSq2, b.pairs2, b.meanRrMs],
        [300, 10.5, 9, 20.5, 8, 800.25]);
    expect(b.toJson(), json);
  });

  test('a damaged block throws instead of giving a broken reading', () {
    for (final (s1, n1, s2, n2, rr) in [
      (100.0, 9, 100.0, 9, 0.0),
      (-1000.0, 9, 100.0, 9, 800.0),
      (100.0, 9, double.nan, 9, 800.0),
      (double.infinity, 9, 100.0, 9, 800.0),
      (100.0, 9, 100.0, -1, 800.0),
      (100.0, -1, 100.0, 9, 800.0),
    ]) {
      final bad = DaytimeBeatBlock(
          startSec: 9 * 86400, sumSq1: s1, pairs1: n1, sumSq2: s2, pairs2: n2, meanRrMs: rr);
      expect(() => daytimeStress(baselineDays: base, today: [bad, ..._day(9, _usual)]),
          throwsArgumentError);
    }
  });

  test('same answer however often it is called', () {
    List<Object> run() => [
          for (final r in daytimeStress(baselineDays: base, today: _day(9, _usual)).value!)
            r.toJson()
        ];
    expect(run(), run());
  });
}
