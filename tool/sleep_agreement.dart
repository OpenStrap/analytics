// Compare paired sleep summaries locally. Example (synthetic minutes):
// echo '[[0,480,400,10,480,440]]' | dart run tool/sleep_agreement.dart 0.8
//
// Supply a JSON array of rows. Each row contains start, end, asleep minutes
// for OpenStrap followed by the same three fields for the comparator.
// Use elapsed minutes from a shared origin per pair, across midnight and DST.
// Match complete main sessions first. Do not zero-fill missing nights.
// Use comparable window definitions. Window length minus asleep time can
// include unknown time, so it cannot by itself identify wake errors.
//
// The argument is the minimum fraction of the longer window covered by
// both recordings. Choose it before comparing and check sensitivity.
// All signed differences are OpenStrap minus comparator. Agreement with
// another device does not establish accuracy. Keep inputs outside the repo.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

double _median(List<double> values) {
  values.sort();
  final mid = values.length ~/ 2;
  // Halve before adding so two huge middle values cannot overflow to Infinity.
  return values[mid] / 2 + values[(values.length - 1) ~/ 2] / 2;
}

Map<String, num> compareSleep(Object? rows, double minimum) {
  if (!(minimum >= 0 && minimum <= 1) || rows is! List) {
    throw const FormatException(
        'Expected a fraction in [0,1] and a JSON array');
  }
  final asleep = <double>[], windows = <double>[], residual = <double>[];
  for (final (i, row) in rows.indexed) {
    if (row is! List ||
        row.length != 6 ||
        !row.every((v) => v is num && v.isFinite)) {
      throw FormatException('Expected six finite numbers in row ${i + 1}');
    }
    final [a, b, x, c, d, y] =
        row.cast<num>().map((v) => v.toDouble()).toList();
    final left = b - a, right = d - c;
    if (!left.isFinite ||
        !right.isFinite ||
        left <= 0 ||
        right <= 0 ||
        x < 0 ||
        x > left ||
        y < 0 ||
        y > right) {
      throw FormatException('Invalid window or sleep duration in row ${i + 1}');
    }
    final overlap = min(b, d) - max(a, c);
    if (overlap <= 0 || overlap / max(left, right) < minimum) continue;
    asleep.add(x - y);
    windows.add(left - right);
    residual.add((left - x) - (right - y));
  }
  return {
    'included': asleep.length,
    'excluded': rows.length - asleep.length,
    if (asleep.isNotEmpty) ...{
      'shorterSleep': asleep.where((v) => v < 0).length,
      'medianSleepDeltaMin': _median(asleep),
      'medianAbsoluteSleepDeltaMin':
          _median(asleep.map((v) => v.abs()).toList()),
      'medianWindowDeltaMin': _median(windows),
      'medianResidualDeltaMin': _median(residual),
    }
  };
}

Future<void> main(List<String> args) async {
  final minimum = args.length == 1 ? double.tryParse(args.single) : null;
  if (minimum == null || !(minimum >= 0 && minimum <= 1)) {
    stderr.writeln(
        'Usage: dart run tool/sleep_agreement.dart <0..1> < pairs.json');
    exitCode = 64;
    return;
  }
  try {
    final input = jsonDecode(await stdin.transform(utf8.decoder).join());
    stdout.writeln(jsonEncode(compareSleep(input, minimum)));
  } on FormatException catch (e) {
    // Avoid printing source excerpts from private exports.
    stderr.writeln(e.message);
    exitCode = 65;
  }
}
