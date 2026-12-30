import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sleep_accel_validate.dart';

void main() {
  late Directory dir;

  // Five epochs from the PSG start: wake, N2, unscored, REM, wake.
  setUp(() {
    dir = Directory.systemTemp.createTempSync('sleep_accel');
    for (final d in ['labels', 'motion', 'heart_rate']) {
      Directory('${dir.path}/$d').createSync();
    }
    File('${dir.path}/labels/7_labeled_sleep.txt')
        .writeAsStringSync('0 0\n30 2\n60 -1\n90 5\n120 0\n');
    File('${dir.path}/heart_rate/7_heartrate.txt')
        .writeAsStringSync('-4.0,99\n31.5,58\n95.2,61\n');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void writeMotion({Set<int> skip = const {}}) {
    final out = StringBuffer('-0.5 9 9 9\n');
    for (var s = 0; s < 150; s++) {
      if (skip.contains(s)) continue;
      out.writeln('$s.1 0.0 0.0 1.0');
      out.writeln('$s.6 0.2 0.0 1.0');
    }
    File('${dir.path}/motion/7_acceleration.txt')
        .writeAsStringSync(out.toString());
  }

  test('the unscored epoch is dropped and splits the recording', () async {
    writeMotion();
    final n = (await loadNight(dir.path, '7', full: true))!;
    expect(n.wake, [true, false, false, true]);
    expect(n.runStarts, [60]);
    expect(n.accel[60].tsMs, 90000);
    expect(n.hr.length, 120);
  });

  test('by default only first to last sleep epoch is kept', () async {
    writeMotion();
    final n = (await loadNight(dir.path, '7'))!;
    expect(n.wake, [false, false]);
    expect(n.accel.first.tsMs, 30000);
  });

  test('heart rate stays 0 in the seconds without a reading', () async {
    writeMotion();
    final n = (await loadNight(dir.path, '7'))!;
    expect(n.hr[1], 58);
    expect(n.hr.where((v) => v != 0), [58, 61]);
  });

  test('an epoch missing one second of acceleration is dropped', () async {
    writeMotion(skip: {40});
    final n = (await loadNight(dir.path, '7', full: true))!;
    expect(n.wake, [true, false, true]);
    expect(n.runStarts, [30]);
  });

  test('acceleration is the mean of the second, or its first sample', () async {
    writeMotion();
    final mean = (await loadNight(dir.path, '7'))!;
    final first = (await loadNight(dir.path, '7', firstSample: true))!;
    expect(mean.accel.first.x, closeTo(0.1, 1e-12));
    expect(first.accel.first.x, 0);
  });

  test('wake score counts and kappa', () {
    final s = WakeScore()
      ..add([true, true, false, false, false, false],
          [true, false, true, false, false, false]);
    expect([s.hit, s.missed, s.falseWake, s.sleep], [1, 1, 1, 3]);
    expect(s.sensitivity, 0.5);
    expect(s.falseWakeRate, 0.25);
    // observed 4/6, chance (2*2 + 4*4)/36 = 5/9.
    expect(s.kappa, closeTo(0.25, 1e-12));
  });
}
