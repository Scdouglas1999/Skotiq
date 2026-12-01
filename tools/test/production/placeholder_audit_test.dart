import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

void main() {
  test('placeholder audit', () async {
    final script = File(toolPath('placeholder_audit'));
    if (!script.existsSync()) {
      throw StateError('Placeholder audit not found: ${script.path}');
    }

    final temp = await Directory.systemTemp.createTemp(
      'skotiq_placeholder_audit_self_test_',
    );
    try {
      await _writePassingFixture(temp);
      await _runAudit(
        script,
        temp,
        outHits: 'reports/audit_hits.txt',
        outHighRisk: 'reports/audit_highrisk.txt',
      );
      final passingHits = _readLines(temp, 'reports/audit_hits.txt');
      final passingHighRisk = _readLines(temp, 'reports/audit_highrisk.txt');
      expect(
        passingHits.length == 1 &&
            passingHits.single.contains(
              'packages/release_fixture/lib/src/info.dart',
            ),
        isTrue,
        reason:
            'passing fixture should report the non-high-risk runtime marker',
      );
      expect(
        passingHighRisk.isEmpty,
        isTrue,
        reason:
            'allowlisted high-risk marker should not appear in high-risk output',
      );

      // Silent-fallback shapes belong to the behavioral register in Dart and
      // Rust; in any other scanned language they stay high-risk here.
      await _writeSilentFallbackFixture(temp);
      await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
      );
      final fallbackHighRisk = _readLines(temp, '.audit_highrisk.txt');
      expect(
        fallbackHighRisk.length == 1 &&
            fallbackHighRisk.single.startsWith('apps/desktop/lib/web/page.js:'),
        isTrue,
        reason:
            'only the non-Dart, non-Rust silent fallback should be high-risk '
            '(got $fallbackHighRisk)',
      );

      await _writeFailingFixture(temp);
      final failing = await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: const ['--fail-on-any-highrisk'],
        allowFailure: true,
      );
      expect(
        failing.exitCode == 1,
        isTrue,
        reason: 'high-risk fixture should fail',
      );
      final failingHighRisk = _readLines(temp, '.audit_highrisk.txt');
      expect(
        failingHighRisk.length == 1 &&
            failingHighRisk.single.contains('UnimplementedError'),
        isTrue,
        reason: 'high-risk fixture should report the unsafe marker',
      );

      await _writeBaselineFixture(temp);
      final baselinePass = await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: const [
          '--compare-highrisk-baseline',
          'baseline/highrisk.txt',
          '--fail-on-new-highrisk',
        ],
      );
      expect(
        baselinePass.exitCode == 0,
        isTrue,
        reason: 'matching baseline should pass',
      );

      await writeFile(temp, 'apps/desktop/lib/bad.dart', '''

  void unsafeRuntimeStub() {
    throw UnimplementedError('release blocker');
  }
  ''');
      final shiftedBaselinePass = await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: const [
          '--compare-highrisk-baseline',
          'baseline/highrisk.txt',
          '--fail-on-new-highrisk',
        ],
      );
      expect(
        shiftedBaselinePass.exitCode == 0,
        isTrue,
        reason: 'baseline comparison should ignore harmless line-number drift',
      );

      // Moving the file keeps the baseline entry attached with no edit.
      await _moveFile(
        temp,
        'apps/desktop/lib/bad.dart',
        'packages/release_fixture/lib/src/moved/worse.dart',
      );
      final movedPass = await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: _compareArgs,
      );
      expect(
        movedPass.exitCode == 0,
        isTrue,
        reason: 'a moved file should stay covered',
      );

      // The same text in a different function is a new, unreviewed marker.
      await writeFile(temp, 'apps/desktop/lib/other.dart', '''

  void anotherStub() {
    throw UnimplementedError('release blocker');
  }
  ''');
      final newSite = await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: _compareArgs,
        allowFailure: true,
      );
      expect(
        newSite.exitCode == 1 &&
            newSite.stderr.toString().contains('apps/desktop/lib/other.dart:3'),
        isTrue,
        reason:
            'a new marker should fail and be named (stderr=${newSite.stderr})',
      );

      // Deleting the code leaves a prunable entry that one command drops.
      await Directory('${temp.path}/apps').delete(recursive: true);
      await Directory('${temp.path}/packages').delete(recursive: true);
      final deletedPass = await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: _compareArgs,
      );
      expect(
        deletedPass.exitCode == 0 &&
            deletedPass.stdout.toString().contains('Prunable: 1'),
        isTrue,
        reason:
            'deleted code should leave the gate green and report a prunable entry',
      );
      await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: [..._compareArgs, '--sync-baseline'],
      );
      expect(
        !File(
          '${temp.path}/baseline/highrisk.txt',
        ).readAsStringSync().contains('UnimplementedError'),
        isTrue,
        reason: '--sync-baseline should drop the entry for deleted code',
      );

      // --accept-new-highrisk records a reviewed marker in the baseline.
      await _writeBaselineFixture(temp);
      await File('${temp.path}/baseline/highrisk.txt').writeAsString('');
      await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: [..._compareArgs, '--accept-new-highrisk'],
      );
      final acceptedPass = await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: _compareArgs,
      );
      expect(
        acceptedPass.exitCode == 0,
        isTrue,
        reason: 'an accepted marker should pass',
      );

      await File('${temp.path}/baseline/highrisk.txt').writeAsString('');
      final baselineFail = await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        extraArgs: const [
          '--compare-highrisk-baseline',
          'baseline/highrisk.txt',
          '--fail-on-new-highrisk',
        ],
        allowFailure: true,
      );
      expect(
        baselineFail.exitCode == 1,
        isTrue,
        reason: 'new high-risk marker compared to baseline should fail',
      );

      // Path-only allowlist entries must be rejected with exit 2.
      await _writePathOnlyAllowlistFixture(temp);
      final pathOnlyResult = await _runAudit(
        script,
        temp,
        outHits: '.audit_hits.txt',
        outHighRisk: '.audit_highrisk.txt',
        allowFailure: true,
      );
      expect(
        pathOnlyResult.exitCode == 2,
        isTrue,
        reason:
            'path-only allowlist entries should be rejected with exit 2 '
            '(actual ${pathOnlyResult.exitCode}, stderr=${pathOnlyResult.stderr})',
      );

      stdout.writeln('Placeholder audit self-test passed.');
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<void> _writePassingFixture(Directory root) async {
  await _resetWorkspace(root);
  await writeFile(root, 'packages/release_fixture/lib/src/info.dart', '''
void infoOnly() {
  // TODO: improve this label later.
}
''');
  await writeFile(root, 'packages/release_fixture/lib/src/allowed.dart', '''
void allowed() {
  throw UnimplementedError('allowlisted release fixture');
}
''');
  // Path-only allowlist entries are rejected; require path:line or
  // path:line:exact_text granularity.
  await writeFile(
    root,
    'docs/production-readiness/placeholder-allowlist.txt',
    'packages/release_fixture/lib/src/allowed.dart:2\n',
  );
  await writeFile(root, 'packages/release_fixture/test/bad_test.dart', '''
void ignoredTestPath() {
  throw UnimplementedError('tests are not runtime paths');
}
''');
}

Future<void> _writeFailingFixture(Directory root) async {
  await _resetWorkspace(root);
  await writeFile(root, 'apps/desktop/lib/bad.dart', '''
void unsafeRuntimeStub() {
  throw UnimplementedError('release blocker');
}
''');
}

Future<void> _writeSilentFallbackFixture(Directory root) async {
  await _resetWorkspace(root);
  await writeFile(root, 'apps/desktop/lib/swallow.dart', '''
void swallow() {
  try {
    run();
  } catch (_) {}
}
''');
  await writeFile(root, 'native/skotiq_native/fixture/src/lib.rs', '''
fn read() -> u32 {
    parse().unwrap_or_default()
}

fn drop_it() {
    write().ok();
}
''');
  await writeFile(root, 'apps/desktop/lib/web/page.js', '''
function swallow() {
  try { run(); } catch (_) {}
}
''');
}

Future<void> _writeBaselineFixture(Directory root) async {
  await _writeFailingFixture(root);
  await writeFile(
    root,
    'baseline/highrisk.txt',
    'path\tscope\trule\tcount\tverdict\ttext\n'
        'apps/desktop/lib/bad.dart\tunsafeRuntimeStub\thighrisk\t1\tbaseline\t'
        "throw UnimplementedError('release blocker');\n",
  );
}

Future<void> _writePathOnlyAllowlistFixture(Directory root) async {
  await _resetWorkspace(root);
  await writeFile(root, 'apps/desktop/lib/bad.dart', '''
void unsafeRuntimeStub() {
  throw UnimplementedError('release blocker');
}
''');
  await writeFile(
    root,
    'docs/production-readiness/placeholder-allowlist.txt',
    'apps/desktop/lib/bad.dart\n',
  );
}

Future<void> _resetWorkspace(Directory root) async {
  for (final path in [
    'apps',
    'packages',
    'native',
    'docs',
    'reports',
    'baseline',
  ]) {
    final dir = Directory('${root.path}/$path');
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  }
  for (final path in ['.audit_hits.txt', '.audit_highrisk.txt']) {
    final file = File('${root.path}/$path');
    if (file.existsSync()) {
      await file.delete();
    }
  }
}

Future<ProcessResult> _runAudit(
  File script,
  Directory root, {
  required String outHits,
  required String outHighRisk,
  List<String> extraArgs = const [],
  bool allowFailure = false,
}) async {
  final result = await Process.run(
    'dart',
    [
      script.path,
      '--out-hits',
      outHits,
      '--out-highrisk',
      outHighRisk,
      // The fixtures are judged against the repository's real scan scope.
      '--scope',
      '${Directory(repoRoot).path}/docs/production-readiness/audit-scope.yaml',
      ...extraArgs,
    ],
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

const _compareArgs = [
  '--compare-highrisk-baseline',
  'baseline/highrisk.txt',
  '--fail-on-new-highrisk',
];

Future<void> _moveFile(Directory root, String from, String to) async {
  final source = File('${root.path}/$from');
  await writeFile(root, to, source.readAsStringSync());
  await source.delete();
}

List<String> _readLines(Directory root, String relativePath) {
  final file = File('${root.path}/$relativePath');
  if (!file.existsSync()) {
    throw StateError('Expected audit output was not written: ${file.path}');
  }
  return file
      .readAsLinesSync()
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
}
