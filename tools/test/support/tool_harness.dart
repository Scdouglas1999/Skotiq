import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// The repository root. `dart test` runs from tools/.
final String repoRoot = () {
  final root = Directory.current.parent.path;
  if (!File('$root/melos.yaml').existsSync()) {
    throw StateError(
      'Run the tools tests from tools/ (found no $root/melos.yaml).',
    );
  }
  return root;
}();

/// The path of `tools/production/<name>.dart`.
String toolPath(String name) => '$repoRoot/tools/production/$name.dart';

/// The repository's audit scope, which the audits read from the tree they scan.
const auditScopePath = 'docs/production-readiness/audit-scope.yaml';

/// A scratch directory, deleted when the test ends.
Directory scratchDir(String name) {
  final dir = Directory.systemTemp.createTempSync('skotiq_${name}_');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

/// Copies the repository's audit scope into [root] at the same path.
void copyAuditScope(Directory root) {
  final target = File('${root.path}/$auditScopePath');
  target.parent.createSync(recursive: true);
  File('$repoRoot/$auditScopePath').copySync(target.path);
}

Future<void> writeFile(Directory root, String relative, String content) async {
  final file = File('${root.path}/$relative');
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
}

String readFile(Directory root, String relative) =>
    File('${root.path}/$relative').readAsStringSync();

Map<String, dynamic> readJson(Directory root, String relative) {
  final file = File('${root.path}/$relative');
  if (!file.existsSync()) {
    throw StateError('Expected report was not written: ${file.path}');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

/// Runs `tools/production/<name>.dart` with [args] in [workingDirectory].
/// Unless [allowFailure], a non-zero exit fails the test with the output.
Future<ProcessResult> runTool(
  String name,
  List<String> args, {
  required String workingDirectory,
  bool allowFailure = false,
}) async {
  final result = await Process.run(Platform.resolvedExecutable, [
    'run',
    toolPath(name),
    ...args,
  ], workingDirectory: workingDirectory);
  if (!allowFailure && result.exitCode != 0) {
    fail(
      '$name exited ${result.exitCode}\n'
      'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
    );
  }
  return result;
}
