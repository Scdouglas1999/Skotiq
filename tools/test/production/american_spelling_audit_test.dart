import 'package:test/test.dart';

import '../support/tool_harness.dart';

// The audit's word split, word list and allowlist cases live in the audit
// itself (`--self-test <dir>`), next to the private rules they exercise.
void main() {
  test('american spelling audit self-test cases pass', () async {
    final dir = scratchDir('american_spelling_audit');
    await runTool('american_spelling_audit', [
      '--self-test',
      dir.path,
    ], workingDirectory: repoRoot);
  });
}
