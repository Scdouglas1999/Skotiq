import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/analytics/analytics_screen.dart';
import 'package:skotiq_app/screens/analytics/widgets/science_campaign_strip.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;
import '../../../../skotiq_core/test/harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the science tab reads session images and target from the host',
      () async {
    final backend = _MockNetworkBackend();
    final timestamp = DateTime.utc(2026, 7, 13);
    final hostImage = DbCapturedImage(
      id: 99,
      filePath: '/host/light.fits',
      fileName: 'light.fits',
      fileFormat: 'fits',
      sessionId: 7,
      targetId: 42,
      frameType: 'light',
      exposureDuration: 120,
      binX: 1,
      binY: 1,
      isPlateSolved: true,
      capturedAt: timestamp,
      createdAt: timestamp,
      isAccepted: true,
    );
    when(() => backend.host.imagingRecords.getAllImageRows()).thenAnswer(
      (_) async => [hostImage.toJson()],
    );
    when(() => backend.host.imagingRecords.getSessionById(7)).thenAnswer(
      (_) async => imagingSessionToWire(
        ImagingSession(
          id: 7,
          targetId: 42,
          startTime: DateTime.utc(2026),
          totalExposures: 0,
          successfulExposures: 0,
          failedExposures: 0,
          totalIntegrationSecs: 0,
          autofocusCount: 0,
          status: 'completed',
        ),
      ),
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

    final rows = container.listen(dbSessionImagesProvider(7), (_, __) {});
    addTearDown(rows.close);
    final images = await container.read(dbSessionImagesProvider(7).future);
    expect(images.single.id, 99);
    expect(
      await container.read(scienceSessionTargetIdProvider(7).future),
      42,
    );
    verify(() => backend.host.imagingRecords.getAllImageRows()).called(1);
    verify(() => backend.host.imagingRecords.getSessionById(7)).called(1);
  });
}
