import 'dart:io';

import 'package:test/test.dart';

import '../../production/gate.dart';

void main() {
  test('every tools test file runs as a gate check', () {
    final run = {
      for (final check in checks)
        if (check.workingDirectory == 'tools')
          for (final argument in check.command)
            if (argument.endsWith('_test.dart')) argument,
    };
    final files = [
      for (final entity in Directory('test').listSync(recursive: true))
        if (entity is File && entity.path.endsWith('_test.dart'))
          entity.path.replaceAll(r'\', '/'),
    ]..sort();
    expect(files, isNotEmpty);
    expect(files.where((file) => !run.contains(file)), isEmpty);
  });

  test('check names are unique', () {
    final names = [for (final check in checks) check.name];
    expect(names.toSet(), hasLength(names.length));
  });
}
