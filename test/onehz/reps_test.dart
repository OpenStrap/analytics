// MOTION — rep counter, replayed on real wrist accelerometer captures.
// Expected values are what the wearer actually did (the fixture's `truth`),
// not whatever the code happens to output.

import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:openstrap_analytics/src/onehz/motion/motion.dart';

class _Capture {
  final List<double> x, y, z;
  final double hz;
  final List<dynamic> truth;
  _Capture(this.x, this.y, this.z, this.hz, this.truth);
}

_Capture _load(String name) {
  final j = jsonDecode(File('test/onehz/fixtures/$name').readAsStringSync())
      as Map<String, dynamic>;
  final scale = (j['scale'] as num).toDouble();
  List<double> axis(String k) =>
      [for (final v in j[k] as List) (v as num) * scale];
  return _Capture(axis('ax'), axis('ay'), axis('az'),
      (j['hz'] as num).toDouble(), j['truth'] as List);
}

List<int> _counts(List<RepSet> sets) => [for (final s in sets) s.reps];

void main() {
  final curls = _load('hammer_curls_3x8.json');

  test('hammer curls: three sets of 8, weight-down movement ignored', () {
    final sets = countRepSets(curls.x, curls.y, curls.z, hz: curls.hz);
    expect(_counts(sets), [8, 8, 8]);
    for (var i = 0; i < 3; i++) {
      expect(sets[i].startS, closeTo(curls.truth[i]['startS'] as num, 3));
      expect(sets[i].endS, closeTo(curls.truth[i]['endS'] as num, 3));
    }
    expect(sets.any((s) => s.endS > 165.5), isFalse);
  });

  test('idle wrist: no sets', () {
    final c = _load('idle_no_reps.json');
    expect(countRepSets(c.x, c.y, c.z, hz: c.hz), isEmpty);
  });

  test('same counts at 104 Hz', () {
    List<double> up(List<double> a) => [
          for (final v in a) ...[v, v, v, v]
        ];
    final sets = countRepSets(up(curls.x), up(curls.y), up(curls.z), hz: 104);
    expect(_counts(sets), [8, 8, 8]);
  });

  test('same counts in any band orientation', () {
    List<double> neg(List<double> a) => [for (final v in a) -v];
    for (final o in [
      [curls.y, curls.z, curls.x],
      [neg(curls.z), curls.x, neg(curls.y)],
      [neg(curls.x), neg(curls.y), neg(curls.z)],
    ]) {
      expect(_counts(countRepSets(o[0], o[1], o[2], hz: curls.hz)), [8, 8, 8]);
    }
  });

  test('all-zero, too short and unusable input give nothing', () {
    final zero = List<double>.filled(26 * 60, 0);
    expect(countRepSets(zero, zero, zero, hz: 26), isEmpty);
    final short = curls.x.sublist(130, 260); // under 6 s
    expect(countRepSets(short, short, short, hz: 26), isEmpty);
    final bad = [...curls.x]..[10] = double.nan;
    expect(countRepSets(bad, curls.y, curls.z, hz: curls.hz), isEmpty);
  });
}
