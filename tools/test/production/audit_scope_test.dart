import 'dart:io';

import 'package:test/test.dart';

import '../../production/src/audit_scope.dart';
import '../support/tool_harness.dart';

void main() {
  late Directory root;
  late AuditScope scope;

  setUp(() async {
    root = scratchDir('audit_scope');
    copyAuditScope(root);
    for (final path in [
      'apps/desktop/lib/main.dart',
      'apps/desktop/lib/build/out.dart',
      'apps/desktop/bin/tool.dart',
      'packages/skotiq_core/lib/src/a.dart',
      'packages/skotiq_core/lib/src/a.g.dart',
      'packages/skotiq_core/lib/src/a.freezed.dart',
      'packages/skotiq_core/lib/src/a_test.dart',
      'packages/skotiq_core/lib/src/notes.md',
      'packages/skotiq_core/test/a_test.dart',
      'packages/skotiq_bridge/lib/src/frb_generated.io.dart',
      'native/skotiq_native/bridge/src/frb_generated.rs',
      'native/skotiq_native/bridge/src/lib.rs',
    ]) {
      await writeFile(root, path, '');
    }
    scope = AuditScope.ofTree(root.path);
  });

  test('a root with * segments expands against the tree, sorted', () {
    expect(
      scope.files(['apps/*/lib', 'packages/*/lib'], extensions: {'.dart'}),
      [
        'apps/desktop/lib/main.dart',
        'packages/skotiq_core/lib/src/a.dart',
        'packages/skotiq_core/lib/src/a_test.dart',
      ],
    );
  });

  test('generated files come back only when asked for', () {
    final all = scope.files(['packages'], generated: true);
    expect(all, contains('packages/skotiq_core/lib/src/a.g.dart'));
    expect(
      all,
      contains('packages/skotiq_bridge/lib/src/frb_generated.io.dart'),
    );
    final handWritten = scope.files(['packages']);
    expect(handWritten.where(scope.isGenerated), isEmpty);
    expect(scope.files(['native/skotiq_native'], extensions: {'.rs'}), [
      'native/skotiq_native/bridge/src/lib.rs',
    ]);
  });

  test('tests: exclude drops test folders and *_test.dart files', () {
    expect(scope.files(['packages/skotiq_core'], tests: TestFiles.exclude), [
      'packages/skotiq_core/lib/src/a.dart',
      'packages/skotiq_core/lib/src/notes.md',
    ]);
  });

  test('excludeDirs replaces the policy exclusions', () {
    expect(scope.files(['apps/desktop/lib']), ['apps/desktop/lib/main.dart']);
    expect(scope.files(['apps/desktop/lib'], excludeDirs: const {}), [
      'apps/desktop/lib/build/out.dart',
      'apps/desktop/lib/main.dart',
    ]);
  });

  test('a file root is returned as itself; a missing root is empty', () {
    expect(scope.files(['apps/desktop/bin/tool.dart', 'apps/mobile/lib']), [
      'apps/desktop/bin/tool.dart',
    ]);
  });
}
