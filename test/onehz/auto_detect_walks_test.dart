import 'package:openstrap_analytics/onehz.dart';
import 'package:test/test.dart';

const _t0 = 1700000040; // a whole minute

/// One entry per minute from [_t0], with a heart rate of [bpm] every second.
Metric<List<DetectedWorkout>> _walks(
  List<int?> steps, {
  int bpm = 98,
  List<SavedWorkoutSpan> exclude = const [],
  List<int>? minuteTs,
}) {
  final hrTs = [
    if (bpm > 0)
      for (var s = 0; s < steps.length * 60; s++) _t0 + s
  ];
  return autoDetectWalks(
    minuteTs: minuteTs ?? [for (var i = 0; i < steps.length; i++) _t0 + i * 60],
    minuteSteps: steps,
    hrTs: hrTs,
    hrBpm: [for (final _ in hrTs) bpm],
    excludeSpans: exclude,
  );
}

List<int?> _min(int n, int? steps) => List.filled(n, steps);

void main() {
  test('a 30 min brisk walk at 98 bpm is suggested, the HR detector misses it',
      () {
    final steps = [..._min(10, 5), ..._min(30, 112), ..._min(10, 0)];
    final w = _walks(steps).value!.single;
    expect(w.startSec, _t0 + 10 * 60);
    expect(w.endSec, _t0 + 40 * 60);
    expect((w.durationMin, w.avgBpm, w.peakBpm, w.sport), (30, 98, 98, 'walking'));

    final hrTs = [for (var s = 0; s < 3000; s++) _t0 + s];
    expect(
        autoDetectWorkouts(
          hrTs: hrTs,
          hrBpm: [for (final _ in hrTs) 98],
          restingBpm: 60,
          maxBpm: 185,
        ).value,
        isEmpty);
  });

  test('too short, or too slow, is not a walk to ask about', () {
    expect(_walks(_min(19, 115)).value, isEmpty);
    expect(_walks(_min(60, 85)).value, isEmpty);
  });

  test('two slow minutes are bridged, three end the walk', () {
    expect(
        _walks([..._min(12, 110), ..._min(2, 20), ..._min(12, 110)])
            .value!
            .single
            .durationMin,
        26);
    expect(_walks([..._min(12, 110), ..._min(3, 20), ..._min(12, 110)]).value,
        isEmpty);
  });

  test('a minute nobody measured ends the walk, null or missing', () {
    expect(_walks([..._min(12, 110), null, ..._min(12, 110)]).value, isEmpty);
    expect(
        _walks(_min(24, 110), minuteTs: [
          for (var i = 0; i < 24; i++) _t0 + (i < 12 ? i : i + 1) * 60
        ]).value,
        isEmpty);
  });

  test('no step counter is absent, not "no walk"', () {
    final m = _walks(_min(60, null));
    expect(m.present, isFalse);
    expect(m.note, 'need_input:step_counter');
  });

  test('a saved workout wins, and no heart rate means no suggestion', () {
    expect(
        _walks(_min(40, 110),
            exclude: [SavedWorkoutSpan(_t0 + 600, _t0 + 1200)]).value,
        isEmpty);
    expect(_walks(_min(40, 110), bpm: 0).value, isEmpty);
  });

  test('a saved workout that only touches the walk does not remove it', () {
    final steps = [..._min(10, 0), ..._min(30, 110), ..._min(10, 0)];
    const start = _t0 + 600, end = _t0 + 2400;
    int found(int from, int to) =>
        _walks(steps, exclude: [SavedWorkoutSpan(from, to)]).value!.length;
    expect(found(end, end + 900), 1);
    expect(found(start - 900, start), 1);
    expect(found(end - 1, end + 900), 0);
    expect(found(start - 900, start + 1), 0);
  });

  test('from 130 steps/min it may be a run, so it has no sport', () {
    String sport(List<int?> steps) => _walks(steps).value!.single.sport;
    expect(sport(_min(25, 129)), 'walking');
    expect(sport(_min(25, 130)), defaultSportLabel);
    // Neither a stop nor a slow half turns a run into a walk.
    expect(sport([..._min(15, 135), ..._min(2, 0), ..._min(15, 135)]),
        defaultSportLabel);
    expect(sport([..._min(12, 150), ..._min(13, 105)]), defaultSportLabel);
  });

  test('exactly 20 minutes at 100 steps/min is a walk, 99 never is', () {
    expect(_walks(_min(20, 100)).value!.single.durationMin, 20);
    expect(_walks(_min(60, 99)).value, isEmpty);
  });

  test('short bursts joined by pauses are not a walk', () {
    List<int?> bursts(int n, List<int> one) => [for (var i = 0; i < n; i++) ...one];
    expect(_walks(bursts(8, [110, 0, 0])).value, isEmpty);
    expect(_walks(bursts(20, [110, 0, 0])).value, isEmpty);
    expect(_walks(bursts(20, [110, 0])).value, isEmpty);
    // Nor do they take a real walk next to them away.
    for (final n in [5, 10, 30]) {
      final after = [..._min(40, 115), ...bursts(n, [0, 0, 110])];
      final before = [...bursts(n, [110, 0, 0]), ..._min(40, 115)];
      final a = _walks(after).value!.single, b = _walks(before).value!.single;
      expect((a.startSec, a.endSec), (_t0, _t0 + 40 * 60));
      expect((b.startSec, b.endSec),
          (_t0 + n * 3 * 60, _t0 + (n * 3 + 40) * 60));
    }
    // A few minutes after a stop are still the walk.
    expect(
        _walks([..._min(20, 115), ..._min(2, 0), ..._min(5, 115)])
            .value!
            .single
            .durationMin,
        27);
  });

  test('a walk beside a longer one in the same stretch is offered too', () {
    final steps = [
      ..._min(20, 110),
      for (var i = 0; i < 15; i++) ...[0, 0, 110],
      ..._min(25, 110),
    ];
    List<(int, int)> found(List<DetectedWorkout> w) => [
          for (final d in w)
            ((d.startSec - _t0) ~/ 60, (d.endSec - _t0) ~/ 60)
        ];
    expect(found(_walks(steps).value!), [(0, 20), (64, 90)]);
    expect(
        found(_walks(steps, exclude: [
          const SavedWorkoutSpan(_t0 + 70 * 60, _t0 + 80 * 60)
        ]).value!),
        [(0, 20)]);
  });

  test('a heart rate seen in under half the minutes is no average', () {
    List<DetectedWorkout> walk(int hrMin) => autoDetectWalks(
          minuteTs: [for (var i = 0; i < 30; i++) _t0 + i * 60],
          minuteSteps: _min(30, 110),
          hrTs: [for (var i = 0; i < hrMin; i++) _t0 + i * 60],
          hrBpm: List.filled(hrMin, 95),
        ).value!;
    expect(walk(1), isEmpty);
    expect(walk(14), isEmpty);
    expect(walk(15).single.avgBpm, 95);

    // Many readings in the same ten minutes still cover only ten.
    expect(
        autoDetectWalks(
          minuteTs: [for (var i = 0; i < 30; i++) _t0 + i * 60],
          minuteSteps: _min(30, 110),
          hrTs: [for (var s = 0; s < 600; s++) _t0 + s],
          hrBpm: List.filled(600, 95),
        ).value,
        isEmpty);
  });

  test('average and peak come from every reading of the walk', () {
    final w = autoDetectWalks(
      minuteTs: [for (var i = 0; i < 30; i++) _t0 + i * 60],
      minuteSteps: _min(30, 110),
      hrTs: [for (var i = 0; i < 30; i++) _t0 + i * 60],
      hrBpm: [for (var i = 0; i < 30; i++) i == 12 ? 120 : 90 + i % 3],
    ).value!.single;
    expect((w.avgBpm, w.peakBpm), (92, 120)); // 2760 / 30
  });

  test('bursts after a walk do not count towards its heart rate', () {
    final steps = [
      ..._min(40, 115),
      for (var i = 0; i < 30; i++) ...[0, 0, 110],
      ..._min(5, 115),
    ];
    final w = autoDetectWalks(
      minuteTs: [for (var i = 0; i < steps.length; i++) _t0 + i * 60],
      minuteSteps: steps,
      hrTs: [for (var i = 0; i < 20; i++) _t0 + i * 60],
      hrBpm: List.filled(20, 95),
    ).value!;
    expect(w.single.durationMin, 40);
  });
}
