import 'package:test/test.dart';

import '../support/tool_harness.dart';

// The audit's classifier and walk cases live in the audit itself
// (`--self-test <dir>`), next to the private rules they exercise.
void main() {
  test('narrative comment audit self-test cases pass', () async {
    final dir = scratchDir('narrative_audit');
    await runTool('narrative_comment_audit', [
      '--self-test',
      dir.path,
    ], workingDirectory: repoRoot);
  });
}
