import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

List<double?> _flat(double hr, int n) => List<double?>.filled(n, hr);

void main() {
  group('hrDriftPct', () {
    final warmup = _flat(110, 10);

    test('flat effort has no drift', () {
      final m = hrDriftPct(_flat(140, 50));
      expect(m.value!.pct, closeTo(0, 1e-9));
      expect(m.value!.minutesUsed, 40);
      expect(m.tier, Tier.estimate);
    });

    test('140 then 147 is 5%, warm-up left out', () {
      final v =
          hrDriftPct([...warmup, ..._flat(140, 20), ..._flat(147, 20)]).value!;
      expect(v.pct, closeTo(5, 1e-9));
      expect(v.firstHalfBpm, closeTo(140, 1e-9));
      expect(v.secondHalfBpm, closeTo(147, 1e-9));
    });

    test('an odd middle minute is in neither half', () {
      final v = hrDriftPct(
          [...warmup, ..._flat(140, 15), 170, ..._flat(147, 15)]).value!;
      expect(v.pct, closeTo(5, 1e-9));
      expect(v.minutesUsed, 30);
    });

    test('a 25-minute session is too short', () {
      expect(hrDriftPct(_flat(140, 25)).present, isFalse);
      expect(hrDriftPct(_flat(140, 30)).present, isTrue);
      expect(hrDriftPct(const []).present, isFalse);
    });

    test('a cool-down tail is left out, missing minutes in it too', () {
      final v = hrDriftPct([
        ...warmup,
        ..._flat(140, 20),
        ..._flat(147, 20),
        110, null, 100, 95, 90, //
      ]).value!;
      expect(v.pct, closeTo(5, 1e-9));
      expect(v.minutesUsed, 40);
    });

    test('absent when the cool-down leaves under 20 minutes', () {
      expect(
          hrDriftPct([...warmup, ..._flat(150, 18), ..._flat(100, 8)]).present,
          isFalse);
    });

    test('a cool-down longer than the effort does not make it count', () {
      expect(
          hrDriftPct([...warmup, ..._flat(150, 18), ..._flat(100, 22)]).present,
          isFalse);
    });

    test('an easier first part does not keep the cool-down in', () {
      final v = hrDriftPct([
        ...warmup,
        ..._flat(140, 20),
        ..._flat(160, 40),
        ..._flat(120, 20),
      ]).value!;
      expect(v.minutesUsed, 60);
      expect(v.pct, closeTo(9.09, 0.01));
    });

    test('a short effort with a cool-down after it is absent', () {
      for (final minutes in [2, 4, 8]) {
        final m = hrDriftPct(
            [...warmup, ..._flat(150, minutes), ..._flat(100, 22)]);
        expect(m.present, isFalse, reason: '$minutes min');
      }
    });

    test('high minutes far apart are not a burst', () {
      const gap = <double?>[null, null, null];
      final m = hrDriftPct([
        ...warmup, ..._flat(140, 20), 190, ...gap, 140, ...gap, 190,
        ..._flat(140, 20), //
      ]);
      expect(m.value!.minutesUsed, 42);
      expect(m.value!.pct.abs(), lessThan(1));
    });

    test('readings with gaps all over give no level', () {
      final m = hrDriftPct([
        ...warmup,
        for (var i = 0; i < 60; i++) i.isEven ? 140.0 : null,
      ]);
      expect(m.present, isFalse);
    });

    test('absent when one half is over 20% missing', () {
      List<double?> holes(int n) {
        final hr = _flat(140, 50); // halves are 10..29 and 30..49
        for (var i = 0; i < n; i++) {
          hr[31 + 2 * i] = null;
        }
        return hr;
      }

      expect(hrDriftPct(holes(4)).present, isTrue);
      expect(hrDriftPct(holes(5)).present, isFalse);
    });

    test('absent when it was not exercise', () {
      expect(hrDriftPct(_flat(90, 60)).present, isFalse);
    });
  });
}
