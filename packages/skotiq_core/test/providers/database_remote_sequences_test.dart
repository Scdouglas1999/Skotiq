import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_remote_protocol/codec.dart';
import '../harness/in_memory_database.dart';
import '../harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

void main() {
  group('allDbSequencesProvider remote parity', () {
    test('polls host sequence-management list on NetworkBackend', () async {
      final backend = _MockNetworkBackend();
      when(() => backend.host.sequences.getSequenceList()).thenAnswer(
        (_) async => [
          {
            'id': 4,
            'name': 'Host LRGB',
            'description': 'notes',
            'rootNodeId': 'root-1',
            'isTemplate': false,
            'createdAt': DateTime(2026, 1, 1).toWireTime(),
            'updatedAt': DateTime(2026, 1, 2).toWireTime(),
          },
        ],
      );

      final container = ProviderContainer(
        overrides: [
          inMemoryDatabaseOverride(),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
        ],
      );
      addTearDown(container.dispose);

      final rows = await container.read(allDbSequencesProvider.future);
      expect(rows, hasLength(1));
      expect(rows.single.id, 4);
      expect(rows.single.name, 'Host LRGB');
      verify(() => backend.host.sequences.getSequenceList()).called(1);
    });
  });
}
