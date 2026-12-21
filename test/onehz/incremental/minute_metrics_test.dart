import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';
import '../support/energy_day.dart';
import '../support/incremental_compare.dart';
import '../support/incremental_fixtures.dart';

void main() {
  // why: an accepted checkpoint must remain identical on an unchanged sync,
  // even when its stored basal rate differs from the current calculator.
  test('restored basal rate survives unchanged sync until repricing', () {
    final profile = energyProfiles['male']!;
    final original = IncrementalMinuteMetrics();
    original.sync([0], [110], restingHr: 54, maxHr: 186, profile: profile);
    final saved = checkpoint(original.toJson());
    final basal = (saved['basalPerMinute'] as num).toDouble() + 1;
    saved['basalPerMinute'] = basal;
    final restored = IncrementalMinuteMetrics.fromJson(saved);
    final accepted = checkpoint(restored.toJson());
    final result = restored.sync([0], [110],
        restingHr: 54, maxHr: 186, profile: profile);
    expect(restored.toJson(), accepted);
    expect(result.minutes!.basalKcalPerMin, basal);
    restored.sync([0, 1], [110, 120],
        restingHr: 54, maxHr: 186, profile: profile);
    expect(restored.toJson()['basalPerMinute'], basal);
    final forced = restored.sync([0, 1], [110, 120],
        restingHr: 54, maxHr: 186, profile: profile, force: true);
    expect(forced.minutes!.basalKcalPerMin, basal - 1);
  });
  // why: a checkpoint priced under an older cadence equation must not be
  // restored, or an unchanged sync would keep its old walking prices next to
  // new ones. One with no cadence-priced minute stays restorable.
  test('checkpoint from another cadence equation is refused', () {
    final profile = energyProfiles['male']!;
    final walked = IncrementalMinuteMetrics();
    walked.sync([0, 1], [60, 60],
        cadenceSpm: [110, 110], restingHr: 54, maxHr: 186, profile: profile);
    final saved = checkpoint(walked.toJson());
    expect(saved['cadencePricing'], 'moore2021');
    expect(() => IncrementalMinuteMetrics.fromJson(saved), returnsNormally);
    final old = Map<String, dynamic>.of(saved)..remove('cadencePricing');
    expect(() => IncrementalMinuteMetrics.fromJson(old),
        throwsA(isA<FormatException>()));
    final other = Map<String, dynamic>.of(saved)..['cadencePricing'] = 'x';
    expect(() => IncrementalMinuteMetrics.fromJson(other),
        throwsA(isA<FormatException>()));

    final hrOnly = IncrementalMinuteMetrics();
    hrOnly.sync([0, 1], [150, 150],
        restingHr: 54, maxHr: 186, profile: profile);
    final plain = checkpoint(hrOnly.toJson())..remove('cadencePricing');
    expect(() => IncrementalMinuteMetrics.fromJson(plain), returnsNormally);
  });
  // why: restored bills and appended HR/walking surplus must share the
  // reported basal, even if the current calculator would choose another rate.
  // proves: CLAIM(restored-minute-pricing)
  // catches: rebuilding the pricer without its checkpoint's basal rate.
  for (final includeMinuteSeries in [true, false]) {
    test('restored basal prices appended surplus series=$includeMinuteSeries',
        () {
      const profile =
          WorkoutUserProfile(weightKg: 80, heightCm: 180, age: 30, sex: 'male');
      const taller =
          WorkoutUserProfile(weightKg: 80, heightCm: 200, age: 30, sex: 'male');
      const keys = [0, 1, 2, 3];
      const hr = [60.0, 150.0, 60.0, 150.0];
      const cadence = <double?>[110, null, 110, null];
      final original = IncrementalMinuteMetrics();
      original.sync(keys.sublist(0, 2), hr.sublist(0, 2),
          cadenceSpm: cadence.sublist(0, 2),
          restingHr: 54,
          maxHr: 186,
          profile: profile);
      final saved = checkpoint(original.toJson());
      // Simulate a checkpoint whose accepted basal differs from today's
      // profile calculation. Height changes basal only, so a fresh computation
      // with the original profile is an oracle for every retained/new bill.
      ((saved['parameters'] as List)[3] as List)[1] = taller.heightCm;
      final restored = IncrementalMinuteMetrics.fromJson(saved);
      final result = restored.sync(keys, hr,
          cadenceSpm: cadence,
          restingHr: 54,
          maxHr: 186,
          profile: taller,
          includeMinuteSeries: includeMinuteSeries);
      final freshState = IncrementalMinuteMetrics();
      final fresh = freshState.sync(keys, hr,
          cadenceSpm: cadence, restingHr: 54, maxHr: 186, profile: profile);
      // Mifflin: (10*80 + 6.25*180 - 5*30 + 5)/1440 = 89/72.
      const basal = 89 / 72;
      // 110 spm is 3.718 METs (Moore 2021); Keytel male at 150 bpm is
      // (-55.0969 + .6309*150 + .1988*80 + .2017*30)/4.184 kcal/min.
      final walking = (Calories.metFromCadenceSpm(110)! - 1) * basal;
      const active = 61.4931 / 4.184 - basal;
      final bills = restored.toJson()['bills'] as List;
      expect(bills[2]['source'], 'cadence');
      expect(bills[2]['walking'], closeTo(walking, 1e-12));
      expect(bills[2]['active'], 0);
      expect(bills[3]['source'], 'hr');
      expect(bills[3]['active'], closeTo(active, 1e-12));
      expect(bills[3]['walking'], 0);
      expect(restored.toJson()['basalPerMinute'], basal);
      expect(result.energy!.basal, basal * 1440);
      expect(result.energy, fresh.energy);
      expect(bills, freshState.toJson()['bills']);
      expect(restored.processedMinutes, 4,
          reason: 'accepted prefix bills remain priced exactly once');
      if (includeMinuteSeries) {
        expect(result.minutes!.basalKcalPerMin, basal);
        expect(result.minutes!.minutes[2].walking, closeTo(walking, 1e-12));
        expect(result.minutes!.minutes[3].active, closeTo(active, 1e-12));
      } else {
        expect(result.minutes, isNull);
      }
    });
  }
  for (final entry in energyProfiles.entries) {
    for (final sex in Sex.values) {
      for (final chunk in [1, 19, 128]) {
        test('minutes profile=${entry.key} sex=$sex chunk=$chunk', () {
          final f = incrementalFixture(minutes: 87);
          var state = IncrementalMinuteMetrics();
          for (final n in prefixSizes(f.hr.length, chunk)) {
            final keys = f.minuteKeys.sublist(0, n), hr = f.hr.sublist(0, n);
            final cadence = f.cadence.sublist(0, n);
            final value = state.sync(keys, hr,
                cadenceSpm: cadence,
                restingHr: 54,
                maxHr: 186,
                sex: sex,
                profile: entry.value,
                quietHrr: .12,
                dayMinutes: 900);
            minuteClose(value, keys, hr,
                cadence: cadence,
                sex: sex,
                profile: entry.value,
                dayMinutes: 900);
            final work = state.processedMinutes;
            state.sync(keys, hr,
                cadenceSpm: cadence,
                restingHr: 54,
                maxHr: 186,
                sex: sex,
                profile: entry.value,
                quietHrr: .12,
                dayMinutes: 900);
            expect(state.processedMinutes, work);
            if (n == 31 || n == f.hr.length) {
              state =
                  IncrementalMinuteMetrics.fromJson(checkpoint(state.toJson()));
            }
          }
          expect(state.processedMinutes, f.hr.length,
              reason: 'each new minute is billed once');
        });
      }
    }
  }
  for (final anchors in <(double?, double?)>[
    (null, null),
    (54, null),
    (null, 186),
    (54, 54),
    (70, 60),
    (double.nan, 186),
    (54, double.infinity),
    (54, 186),
  ]) {
    test('minute measured HR anchor gates $anchors', () {
      final f = incrementalFixture(minutes: 31);
      final profile = energyProfiles['male']!;
      final state = IncrementalMinuteMetrics();
      final value = state.sync(f.minuteKeys, f.hr,
          restingHr: anchors.$1,
          maxHr: anchors.$2,
          profile: profile,
          quietHrr: .12);
      minuteClose(value, f.minuteKeys, f.hr,
          rhr: anchors.$1, maxHr: anchors.$2, profile: profile);
    });
  }
  for (final quiet in <double?>[null, 0, -.1, .12, double.nan]) {
    test('minute quiet waking HRR gate $quiet', () {
      final f = incrementalFixture(minutes: 31);
      minuteClose(
          IncrementalMinuteMetrics().sync(f.minuteKeys, f.hr,
              restingHr: 54, maxHr: 186, quietHrr: quiet),
          f.minuteKeys,
          f.hr,
          quietHrr: quiet);
    });
  }
  test('minute sparse arbitrary keyed edits bill only affected minutes', () {
    final f = incrementalFixture(minutes: 50);
    final profile = energyProfiles['female']!;
    var keys = [...f.minuteKeys], hr = [...f.hr];
    var cadence = [...f.cadence];
    final state = IncrementalMinuteMetrics();
    MinuteMetrics sync() => state.sync(keys, hr,
        cadenceSpm: cadence,
        restingHr: 54,
        maxHr: 186,
        profile: profile,
        quietHrr: .12);
    void check() =>
        minuteClose(sync(), keys, hr, cadence: cadence, profile: profile);
    check();
    expect(state.processedMinutes, 50);
    hr[11] += 29;
    check();
    expect(state.processedMinutes, 51);
    cadence[22] = 123;
    check();
    expect(state.processedMinutes, 52);
    keys.insert(5, 27999999);
    hr.insert(5, 95);
    cadence.insert(5, 120);
    check();
    expect(state.processedMinutes, 53);
    keys.removeAt(8);
    hr.removeAt(8);
    cadence.removeAt(8);
    check();
    expect(state.processedMinutes, 53,
        reason: 'deletion removes existing bill');
    keys = keys.reversed.toList();
    hr = hr.reversed.toList();
    cadence = cadence.reversed.toList();
    check();
    expect(state.processedMinutes, 53,
        reason: 'same keyed minutes may be reordered');
    keys[0] += 10000;
    check();
    expect(state.processedMinutes, 54);
    final work = state.processedMinutes;
    minuteClose(
        state.sync(keys, hr,
            cadenceSpm: cadence,
            restingHr: 54,
            maxHr: 186,
            profile: profile,
            quietHrr: .12,
            force: true),
        keys,
        hr,
        cadence: cadence,
        profile: profile);
    expect(state.processedMinutes - work, keys.length);
  });
  test(
      'minute parameter changes recompute sex, profiles, anchors and day totals',
      () {
    final f = incrementalFixture(minutes: 47);
    final state = IncrementalMinuteMetrics();
    for (final entry in energyProfiles.entries) {
      for (final sex in Sex.values) {
        for (final rhr in [54.0, 65.0]) {
          final value = state.sync(f.minuteKeys, f.hr,
              cadenceSpm: f.cadence,
              restingHr: rhr,
              maxHr: 190,
              profile: entry.value,
              sex: sex,
              quietHrr: .18,
              dayMinutes: 700);
          minuteClose(value, f.minuteKeys, f.hr,
              cadence: f.cadence,
              rhr: rhr,
              maxHr: 190,
              profile: entry.value,
              sex: sex,
              quietHrr: .18,
              dayMinutes: 700);
        }
      }
    }
    final p = energyProfiles['male']!;
    minuteClose(
        state.sync(f.minuteKeys, f.hr,
            restingHr: 54,
            maxHr: 186,
            profile: p,
            dayMinutes: 0,
            quietHrr: .12),
        f.minuteKeys,
        f.hr,
        profile: p,
        dayMinutes: 0);
    minuteClose(
        state.sync(f.minuteKeys, f.hr,
            restingHr: 54,
            maxHr: 186,
            profile: p,
            dayMinutes: 900,
            quietHrr: .12),
        f.minuteKeys,
        f.hr,
        profile: p,
        dayMinutes: 900);
  });
  test('minute nonfinite HR/cadence and absent HR use exact abstentions', () {
    final day = energyDay(n: 100);
    final keys = List.generate(day.hr.length, (i) => i * 3);
    final p = energyProfiles['nonbinary']!;
    final state = IncrementalMinuteMetrics();
    for (final n in prefixSizes(day.hr.length, 13)) {
      final k = keys.sublist(0, n),
          h = day.hr.sublist(0, n),
          c = day.cadence.sublist(0, n);
      minuteClose(
          state.sync(k, h,
              cadenceSpm: c,
              restingHr: 54,
              maxHr: 186,
              profile: p,
              quietHrr: .12),
          k,
          h,
          cadence: c,
          profile: p);
    }
  });
  test(
      'minute JSON checkpoint continues exact precision with keyed replacement',
      () {
    final f = incrementalFixture(minutes: 61);
    final hr = f.hr.map((x) => x + .0123456789123).toList();
    final p = energyProfiles['male']!;
    final first = IncrementalMinuteMetrics();
    first.sync(f.minuteKeys.sublist(0, 31), hr.sublist(0, 31),
        restingHr: 54, maxHr: 186, profile: p, quietHrr: .12);
    final state = IncrementalMinuteMetrics.fromJson(checkpoint(first.toJson()));
    hr[17] += 5.123456789123;
    minuteClose(
        state.sync(f.minuteKeys, hr,
            restingHr: 54, maxHr: 186, profile: p, quietHrr: .12),
        f.minuteKeys,
        hr,
        profile: p);
    expect(state.processedMinutes, 62);
  });
  test(
      'minute real capture means and sparse keys match batch load and calories',
      () {
    final f = realIncrementalFixture();
    expect(f.hr.length, 15);
    final p = energyProfiles['male']!;
    final state = IncrementalMinuteMetrics();
    for (var n = 0; n <= f.hr.length; n++) {
      final k = f.minuteKeys.sublist(0, n), h = f.hr.sublist(0, n);
      minuteClose(
          state.sync(k, h,
              restingHr: 54, maxHr: 186, profile: p, quietHrr: .12),
          k,
          h,
          profile: p);
    }
  });

  // why: a basal rate is energy per minute at rest, never negative. A checkpoint
  // carrying -1 decoded, passed through an unchanged-parameter sync, and then
  // priced an appended walking minute (HR 60, cadence 110, resting HR 54, max HR
  // 186) at a walking surplus of -3, a contribution the next restore refuses.
  // catches: IncrementalMinuteMetrics.fromJson accepting a finite negative rate.
  group('a negative basal rate is refused', () {
    final profile = energyProfiles['male']!;

    Map<String, dynamic> saved() {
      final original = IncrementalMinuteMetrics();
      original.sync([0], [110], restingHr: 54, maxHr: 186, profile: profile);
      return checkpoint(original.toJson());
    }

    test('restoring a checkpoint whose basalPerMinute is negative', () {
      expect(() => IncrementalMinuteMetrics.fromJson(saved()), returnsNormally);
      for (final bad in [-1.0, -1e-9, -1e300]) {
        final json = saved()..['basalPerMinute'] = bad;
        expect(() => IncrementalMinuteMetrics.fromJson(json),
            throwsFormatException,
            reason: 'basalPerMinute $bad');
      }
    });

    test('zero and a larger rate are still accepted', () {
      for (final ok in [0.0, 1.2, 5.0]) {
        final json = saved()..['basalPerMinute'] = ok;
        // A bill that is not a rest or cadence minute needs no particular
        // rate, so these restore.
        expect(() => IncrementalMinuteMetrics.fromJson(json), returnsNormally,
            reason: 'basalPerMinute $ok');
      }
    });

    test('no restored state can price a walking minute at a negative surplus',
        () {
      // The rate that used to be accepted, then the appended minute from the
      // thread: with the check, restoration stops before any minute is priced.
      final json = saved()..['basalPerMinute'] = -1.0;
      expect(() => IncrementalMinuteMetrics.fromJson(json), throwsFormatException);
      // A valid rate prices that minute at a non-negative surplus.
      final state = IncrementalMinuteMetrics.fromJson(saved());
      final result = state.sync([0, 1], [110, 60],
          cadenceSpm: [null, 110],
          restingHr: 54, maxHr: 186, profile: profile);
      for (final m in result.minutes!.minutes) {
        if (m.abstained != null) continue;
        if (m.active != null) expect(m.active, greaterThanOrEqualTo(0));
        if (m.walking != null) expect(m.walking, greaterThanOrEqualTo(0));
      }
    });

    test('a negative or non-finite basal override prices nothing', () {
      for (final bad in [-1.0, -1e-9, double.nan, double.infinity,
          double.negativeInfinity]) {
        expect(
            Calories.minuteEnergyPricer(
                profile: profile,
                hrmax: 186,
                restingHr: 54,
                basalKcalPerMin: bad),
            isNull,
            reason: 'override $bad');
      }
      for (final ok in [0.0, 1.0, 1.4]) {
        final pricer = Calories.minuteEnergyPricer(
            profile: profile, hrmax: 186, restingHr: 54, basalKcalPerMin: ok);
        expect(pricer, isNotNull, reason: 'override $ok');
        expect(pricer!.basalKcalPerMin, ok);
        // The thread's minute: surplus is never below zero.
        final bill = pricer.price(60, 110);
        expect(bill.active, greaterThanOrEqualTo(0));
        expect(bill.walking, greaterThanOrEqualTo(0));
      }
    });
  });
}
