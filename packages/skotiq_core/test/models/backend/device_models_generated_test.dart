import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../../tool/generate_device_models.dart';

void main() {
  test('the device models match the FRB types they mirror', () {
    for (final MapEntry(key: path, value: content) in generateAll().entries) {
      expect(
        File(path).readAsStringSync(),
        content,
        reason:
            '$path is stale: the FRB types or the spec changed. Regenerate '
            'with `dart run tool/generate_device_models.dart` in '
            'packages/skotiq_core.',
      );
    }
  });

  test(
    'the generator runs under plain Dart',
    () async {
      final result = await Process.run('dart', [
        'run',
        'tool/generate_device_models.dart',
        '--check',
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
