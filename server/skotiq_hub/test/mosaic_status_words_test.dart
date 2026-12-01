import 'dart:convert';
import 'dart:io';

import 'package:skotiq_hub/skotiq_hub.dart';
import 'package:test/test.dart';

import '../../../packages/skotiq_core/test/harness/fixture.dart';

void main() {
  /// Regenerate with `SKOTIQ_WRITE_FIXTURES=1 dart test
  /// test/mosaic_status_words_test.dart`; skotiq_core reads the same file.
  test('the mosaic status words the hub writes are the fixture', () {
    final words = [for (final status in HubMosaicStatus.values) status.wire];
    final fixture = fixtureFile('wire_words/collab_mosaic_status.json');
    if (Platform.environment.containsKey('SKOTIQ_WRITE_FIXTURES')) {
      fixture.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(words)}\n',
      );
      return;
    }
    expect(jsonDecode(fixture.readAsStringSync()), words);
  });
}
