import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/services/sync/sync_service.dart';
import 'package:skotiq_core/src/utils/file_name_component.dart';

void main() {
  const cases = <String, String>{
    'NYX-rig': 'NYX-rig',
    '  rig.local  ': 'rig.local',
    'my rig/2': 'my-rig-2',
    'Ünïcode': '-n-code',
    'a_b.c-d': 'a_b.c-d',
    '': '',
    '   ': '',
  };

  test('fileNameComponent keeps only [A-Za-z0-9._-]', () {
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(fileNameComponent(key), value, reason: '"$key"');
    }
  });

  test('a sync machine name falls back to skotiq when nothing is left', () {
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(
        SyncService.sanitizeMachineName(key),
        value.isEmpty ? 'skotiq' : value,
        reason: '"$key"',
      );
    }
  });
}
