// The app renders `${...}` templates in the grammar the sequencer does:
// test_fixtures/interpolation_catalog/render_cases.json, which the
// sequencer's `the_sequencer_renders_the_shared_template_cases` also reads.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

import '../harness/fixture.dart';

void main() {
  final pinned =
      fixture('interpolation_catalog/render_cases.json')
          as Map<String, dynamic>;
  final values = (pinned['values'] as Map<String, dynamic>)
      .cast<String, String>();
  for (final c in (pinned['cases'] as List).cast<Map<String, dynamic>>()) {
    final template = c['template'] as String;
    test('renders $template', () {
      final rendered = renderInterpolation(
        template,
        valueOf: (name) => values[name],
        unformatted: (value, _) => value,
      );
      expect(rendered, (c['expected'] ?? c['app']) as String);
    });
  }
}
