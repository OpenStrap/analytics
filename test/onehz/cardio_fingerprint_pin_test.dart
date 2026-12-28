import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

void main() {
  test('row fingerprints stay stable across releases', () {
    // Persisted caches are keyed on these; a change needs a version bump.
    final cache = CardioRowCache();
    cardioEpochFeatures(
      [for (var i = 0; i < 90; i++) 55.0 + i % 7],
      [for (var i = 0; i < 90; i++) AccelSample(i * 1000.0, 0, -0.1, 1.0)],
      rrMs: [for (var i = 0; i < 90; i++) 1000.0 + i % 11],
      rrTsMs: [for (var i = 0; i < 90; i++) i * 1000.0],
      rowCache: cache,
    );
    expect(
        [for (final r in cache.toJson()['rows'] as List) (r as Map)['fingerprint']],
        [
          '-4120393210241242312',
          '-799387700888659194',
          '-6751796060063532436',
        ]);
  });
}
