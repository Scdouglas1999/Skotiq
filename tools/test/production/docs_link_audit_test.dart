import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

void main() {
  test('docs link audit', () async {
    final script = File(toolPath('docs_link_audit'));
    if (!script.existsSync()) {
      throw StateError('Docs link audit not found: ${script.path}');
    }

    final temp = await Directory.systemTemp.createTemp(
      'skotiq_docs_link_audit_self_test_',
    );
    copyAuditScope(temp);
    try {
      await _writePassingFixture(temp);
      await _runAudit(script, temp);
      final passing = _readJson(
        temp,
        'docs/production-readiness/docs-link-audit.json',
      );
      expect(
        passing['markdownFileCount'] == 4,
        isTrue,
        reason: 'should scan Markdown files',
      );
      expect(
        passing['checkedLocalLinkCount'] == 3,
        isTrue,
        reason: 'should count local links and skip anchors/external links',
      );
      expect(
        passing['brokenLocalLinkCount'] == 0,
        isTrue,
        reason: 'passing fixture should have no broken local links',
      );
      final passingMarkdown = File(
        '${temp.path}/docs/production-readiness/docs-link-audit.md',
      ).readAsStringSync();
      expect(
        passingMarkdown.contains('No broken local docs links found.'),
        isTrue,
        reason: 'passing markdown should report no broken links',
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
        'docs/production-readiness/docs-link-audit.json',
      );
      expect(
        failing['brokenLocalLinkCount'] == 1,
        isTrue,
        reason: 'failing fixture should report one broken local link',
      );
      final brokenLinks = failing['brokenLocalLinks'] as List? ?? const [];
      expect(
        brokenLinks.single['target'] == 'missing.md',
        isTrue,
        reason: 'failing fixture should preserve the broken target',
      );

      stdout.writeln('Docs link audit self-test passed.');
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<void> _writePassingFixture(Directory root) async {
  await writeFile(root, 'docs/index.md', '''
# Index

[Guide](guide.md)
[Nested](nested/topic.md)
[Path with spaces](nested/path%20with%20spaces.md)
[External](https://example.invalid)
[Anchor only](#details)
''');
  await writeFile(root, 'docs/guide.md', '# Guide\n');
  await writeFile(root, 'docs/nested/topic.md', '# Topic\n');
  await writeFile(root, 'docs/nested/path with spaces.md', '# Spaces\n');
}

Future<void> _writeFailingFixture(Directory root) async {
  await _deleteDocs(root);
  await writeFile(root, 'docs/index.md', '''
# Index

[Missing](missing.md)
[External](https://example.invalid)
''');
}

Future<void> _deleteDocs(Directory root) async {
  final docs = Directory('${root.path}/docs');
  if (docs.existsSync()) {
    await docs.delete(recursive: true);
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
