import 'package:test/test.dart';

import '../../tool/stager_harness.dart' show wakeByStage;

void main() {
  test('Wake calls use each reference row, including other sleep errors', () {
    expect(
      wakeByStage([
        [8, 1, 0, 3],
        [2, 6, 1, 1],
        [0, 1, 3, 0],
        [1, 0, 0, 2],
      ]),
      'Light 2/10 (20.0%)  Deep 0/4 (0.0%)  REM 1/3 (33.3%)',
    );
  });

  test('absent reference stages have no rate even when predicted', () {
    expect(
      wakeByStage([
        [0, 0, 1, 1],
        [3, 0, 0, 0],
        [0, 0, 0, 0],
        [0, 0, 0, 0],
      ]),
      'Light 3/3 (100.0%)  Deep n/a  REM n/a',
    );
  });
}
