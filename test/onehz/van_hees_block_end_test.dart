// van Hees block end: the last immobile start second certifies the win-1 s
// after it, so a block ends where the stillness ends, not one window early.

import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

/// still for [stillSec], then a wrist flipping 60 degrees every second.
List<AccelSample> _stillThenMoving(int stillSec, int movingSec) => [
      for (var t = 0; t < stillSec + movingSec; t++)
        t < stillSec
            ? AccelSample(t * 1000.0, 0, 0, 1.0)
            : AccelSample(t * 1000.0, 0, t.isEven ? 0.0 : 0.87, t.isEven ? 1.0 : 0.5)
    ];

void main() {
  test('offset lands where stillness ends', () {
    final m = vanHeesSleepWindow(_stillThenMoving(3600, 600));
    expect(m.value, isNotNull);
    expect(m.value!.offsetIdx, closeTo(3600, 5));
    expect(m.value!.sptSec, closeTo(3600, 5));
  });

  test('about 7 min of stillness is found (was ~10 min floor)', () {
    final m = vanHeesSleepWindow(_stillThenMoving(420, 600));
    expect(m.value, isNotNull);
    expect(m.value!.offsetIdx, closeTo(420, 5));
  });
}
