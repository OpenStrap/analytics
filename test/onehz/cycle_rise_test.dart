// Pinned answers of the ovulation maths: 400 made-up evenings, with missing
// nights and broken readings.
import 'dart:convert';
import 'dart:io';

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

void main() {
  test('same answers on 400 evenings', () {
    final cases = jsonDecode(
        File('test/fixtures/cycle_cases.json').readAsStringSync()) as List;
    expect(cases.length, 400);
    for (final (i, c) in cases.indexed) {
      final evidence = [
        for (final MapEntry(:key, :value) in (c['nights'] as Map).entries)
          cycleRiseEvidence(
              [for (final v in value as List) (v as num?)?.toDouble()],
              CycleSignal.values.byName(key as String),
              lead: c['lead'] as int)
      ];
      for (final (k, j) in [0, 6, 12, 20].indexed) {
        expect(evidence.fold(0.0, (s, e) => s + e[j]),
            closeTo((c['evidence'] as List)[k] as num, 2e-4),
            reason: 'case $i');
      }
      final lengths = (c['lengths'] as List).cast<int>();
      final b = CycleBelief(
          lengths,
          [for (final o in c['ovulated'] as List) (o[0] as int, o[1] as int)],
          evidence);
      final r = b.on(c['day'] as int), known = lengths.isNotEmpty;
      final (a, z) = b.nextRange(known: known);
      final (p, q) = b.ovulationRange(known: known);
      expect(
          [r.ovulation, r.next, r.confirmed, a, z, p, q],
          [
            c['ovulation'],
            c['next'],
            c['confirmed'],
            ...c['nextRange'] as List,
            ...c['ovulationRange'] as List
          ],
          reason: 'case $i');
    }
  });
}
