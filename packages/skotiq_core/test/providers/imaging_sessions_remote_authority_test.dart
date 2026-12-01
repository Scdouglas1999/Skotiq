import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import '../harness/host_session_row.dart';
import '../harness/in_memory_database.dart';
import '../harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

void main() {
  setUpAll(() {
    registerFallbackValue(const Stream<SkotiqEvent>.empty());
  });

  group('imaging sessions remote authority', () {
    test('HostStateChanged session invalidates allSessionsProvider', () async {
      final backend = _MockNetworkBackend();
      when(
        () => backend.eventStream,
      ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
      when(() => backend.host.imagingRecords.getAllSessions()).thenAnswer(
        (_) async => [
          hostSessionRow(
            id: 1,
            name: 'Night 1',
            startTime: DateTime(2025, 1, 1),
            status: 'active',
          ),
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

      await container.read(allSessionsProvider.future);
      clearInteractions(backend);
      backend.host.all.forEach(clearInteractions);

      when(() => backend.host.imagingRecords.getAllSessions()).thenAnswer(
        (_) async => [
          hostSessionRow(
            id: 1,
            name: 'Night 1',
            startTime: DateTime(2025, 1, 1),
            endTime: DateTime(2025, 1, 2),
          ),
          hostSessionRow(
            id: 2,
            name: 'Night 2',
            startTime: DateTime(2025, 1, 3),
            status: 'active',
          ),
        ],
      );

      applyHostLocalSyncEvent(
        container,
        buildHostMutationEvent(
          entityType: HostMutationEntity.session,
          action: HostMutationAction.created,
          entityId: '2',
        ),
      );

      final sessions = await container.read(allSessionsProvider.future);
      expect(sessions, hasLength(2));
      expect(sessions.map((session) => session.id), [2, 1]);
      verify(
        () => backend.host.imagingRecords.getAllSessions(),
      ).called(greaterThanOrEqualTo(1));
    });

    test(
      'HostStateChanged capturedImage invalidates allDbImagesProvider',
      () async {
        final backend = _MockNetworkBackend();
        when(
          () => backend.eventStream,
        ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
        when(() => backend.host.imagingRecords.getAllImageRows()).thenAnswer(
          (_) async => [
            {
              'id': 10,
              'filePath': '/a.fits',
              'fileName': 'a.fits',
              'fileFormat': 'fits',
              'frameType': 'light',
              'exposureDuration': 60.0,
              'binX': 1,
              'binY': 1,
              'capturedAt': DateTime(2025, 1, 1).millisecondsSinceEpoch,
              'createdAt': DateTime(2025, 1, 1).millisecondsSinceEpoch,
              'isPlateSolved': false,
              'isAccepted': true,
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

        await container.read(allDbImagesProvider.future);
        clearInteractions(backend);
        backend.host.all.forEach(clearInteractions);

        when(() => backend.host.imagingRecords.getAllImageRows()).thenAnswer(
          (_) async => [
            {
              'id': 10,
              'filePath': '/a.fits',
              'fileName': 'a.fits',
              'fileFormat': 'fits',
              'frameType': 'light',
              'exposureDuration': 60.0,
              'binX': 1,
              'binY': 1,
              'capturedAt': DateTime(2025, 1, 1).millisecondsSinceEpoch,
              'createdAt': DateTime(2025, 1, 1).millisecondsSinceEpoch,
              'isPlateSolved': false,
              'isAccepted': true,
            },
            {
              'id': 11,
              'filePath': '/b.fits',
              'fileName': 'b.fits',
              'fileFormat': 'fits',
              'frameType': 'light',
              'exposureDuration': 120.0,
              'binX': 1,
              'binY': 1,
              'capturedAt': DateTime(2025, 1, 2).millisecondsSinceEpoch,
              'createdAt': DateTime(2025, 1, 2).millisecondsSinceEpoch,
              'isPlateSolved': false,
              'isAccepted': true,
            },
          ],
        );

        applyHostLocalSyncEvent(
          container,
          buildHostMutationEvent(
            entityType: HostMutationEntity.capturedImage,
            action: HostMutationAction.created,
            entityId: '11',
          ),
        );

        final images = await container.read(allDbImagesProvider.future);
        expect(images, hasLength(2));
        expect(images.map((image) => image.id), [11, 10]);
        verify(
          () => backend.host.imagingRecords.getAllImageRows(),
        ).called(greaterThanOrEqualTo(1));
      },
    );
  });
}
