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
      String? valueOf(String name) => values[name];
      final rendered = renderInterpolation(
        template,
        valueOf: valueOf,
        unformatted: (value, _) => value,
      );
      final refusal = interpolationRefusal(template, valueOf: valueOf);
      if (c['refused'] == true) {
        expect(refusal, isNotNull);
        expect(rendered, c['app'] as String);
      } else {
        expect(refusal, isNull);
        expect(rendered, c['expected'] as String);
      }
    });
  }
}
