import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

void main() {
  test('dependency hygiene', () async {
    final script = File(toolPath('dependency_hygiene'));
    if (!script.existsSync()) {
      throw StateError('Dependency hygiene audit not found: ${script.path}');
    }

    final temp = await Directory.systemTemp.createTemp(
      'skotiq_dependency_hygiene_self_test_',
    );
    try {
      await _writePassingFixture(temp);
      await _runAudit(script, temp);
      final passing = _readJson(
        temp,
        'docs/production-readiness/dependency-hygiene.json',
      );
      expect(
        passing['passed'] == true,
        isTrue,
        reason: 'passing fixture should pass',
      );
      expect(
        passing['packageCount'] == 2,
        isTrue,
        reason: 'passing fixture should scan packages',
      );
      expect(
        passing['violationCount'] == 0,
        isTrue,
        reason: 'passing fixture should have no dependency violations',
      );
      final packages = passing['packages'] as List? ?? const [];
      expect(
        packages.any(
          (pkg) =>
              pkg['packageName'] == 'good_app' &&
              pkg['missingDirectDependencies'].isEmpty,
        ),
        isTrue,
        reason:
            'passing fixture should report good_app with no missing dependencies',
      );

      await _writeFailingFixture(temp);
      final failingResult = await _runAudit(script, temp, allowFailure: true);
      expect(
        failingResult.exitCode == 1,
        isTrue,
        reason: 'failing fixture should fail',
      );
      final failing = _readJson(
        temp,
        'docs/production-readiness/dependency-hygiene.json',
      );
      expect(
        failing['passed'] == false,
        isTrue,
        reason: 'failing report should not pass',
      );
      expect(
        failing['violationCount'] == 1,
        isTrue,
        reason: 'failing fixture should report one dependency violation',
      );
      final violations = failing['violations'] as List? ?? const [];
      expect(
        violations.single['dependencyName'] == 'collection',
        isTrue,
        reason: 'failing fixture should identify the undeclared package import',
      );

      stdout.writeln('Dependency hygiene self-test passed.');
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<void> _writePassingFixture(Directory root) async {
  await _resetWorkspace(root);
  await writeFile(root, 'apps/good_app/pubspec.yaml', '''
name: good_app
dependencies:
  meta: any
dev_dependencies:
  test: any
''');
  await writeFile(root, 'apps/good_app/lib/main.dart', '''
import 'package:meta/meta.dart';
import 'package:good_app/main.dart';

@visibleForTesting
void entrypoint() {}
''');
  await writeFile(root, 'packages/no_lib/pubspec.yaml', '''
name: no_lib
dependencies:
  path: any
''');
}

Future<void> _writeFailingFixture(Directory root) async {
  await _resetWorkspace(root);
  await writeFile(root, 'apps/bad_app/pubspec.yaml', '''
name: bad_app
dependencies:
  meta: any
''');
  await writeFile(root, 'apps/bad_app/lib/main.dart', '''
import 'package:collection/collection.dart';

void entrypoint() {
  const DeepCollectionEquality().equals([], []);
}
''');
}

Future<void> _resetWorkspace(Directory root) async {
  for (final path in ['apps', 'packages', 'docs']) {
    final dir = Directory('${root.path}/$path');
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  }
  copyAuditScope(root);
}

Future<ProcessResult> _runAudit(
  File script,
  Directory root, {
  bool allowFailure = false,
}) async {
  final result = await Process.run(
    'dart',
    [script.path],
    workingDirectory: root.path,
    runInShell: Platform.isWindows,
  );
  if (!allowFailure && result.exitCode != 0) {
    throw StateError(
      '${script.path} failed with exit ${result.exitCode}\n'
      'stdout:\n${result.stdout}\n'
      'stderr:\n${result.stderr}',
    );
  }
  return result;
}

Map<String, dynamic> _readJson(Directory root, String relativePath) {
  final file = File('${root.path}/$relativePath');
  if (!file.existsSync()) {
    throw StateError('Expected report was not written: ${file.path}');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}
