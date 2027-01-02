// Counters move for direct algorithm/output changes, including rounding and
// abstention. Dependency-only changes propagate through deps.
import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

void main() {
  test('PR output changes move their owning groups past counter 1', () {
    const changed = {
      'found.core', // Lomb-Scargle first-sample origin.
      'found.rr_correction', // Artifact-run cap, already bumped.
      'found.energy', // Floor negative adjusted minutes in hourly energy.
      'sleep.stage', // Already bumped; also owns adopted HRV staging paths.
      'hrv.freq', // HRV aggregator rounding and invalid-time abstention.
      'night.rhythm', // Cosinor/circadian and gap-aware irregular screening.
      'activity.load', // TRIMP, CTL/ATL and time-in-zone aggregation.
      'day.blocks', // A motion-confirmed workout window is kept past the cap.
    };
    // Moved again since: found.core to 3 (Lomb-Scargle recurrence), and
    // hrv.freq and sleep.stage to 3 (low-HR RMSSD gate abstention;
    // sleep.stage's session avgHrv reads the same gate), and night.rhythm to
    // 3 (RSA respiratory rate at a low heart rate).
    const since = {
      'found.core': 3,
      'hrv.freq': 4, // 4: motion-confirmed breathing (abstention)
      'sleep.stage': 8, // 7: long awakening in a typed window, 8: band awake lead
      'night.rhythm': 3,
    };
    expect({for (final g in kAnalyticsGroupRegistry.groups)
      if (g.counter != 1) g.id: g.counter},
      {for (final id in changed) id: since[id] ?? (id == 'found.energy' ? 3 : 2)}); // found.energy 3: #111 implausible-day abstention
  });
}
