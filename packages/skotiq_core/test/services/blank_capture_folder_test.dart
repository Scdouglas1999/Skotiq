import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart';
import 'package:skotiq_core/src/models/imaging/imaging_models.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/disk_space_provider.dart';
import 'package:skotiq_core/src/providers/equipment_provider.dart';
import 'package:skotiq_core/src/providers/imaging_service_providers.dart';
import 'package:skotiq_core/src/providers/science/science_processing_service_provider.dart';
import 'package:skotiq_core/src/providers/settings_provider.dart';
import 'package:skotiq_core/src/services/science/science_processing_service.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';

import '../harness/event_wire.dart';
import '../harness/in_memory_database.dart';
import '../mocks/mock_backend.dart';

class _BlankFolderSettings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async =>
      const AppSettingsState(imageOutputPath: '   ');
}

class _NoOpScience extends ScienceProcessingService {
  _NoOpScience(Ref ref) : super(scienceProcessingDepsOf(ref));

  @override
  Future<void> processCapturedFrame({
    required String imagePath,
    String? deviceId,
    int? capturedImageId,
    int? sessionId,
  }) async {}
}

class _Backend extends BackendNotifier {
  _Backend(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

void main() {
  setUpAll(() {
    registerMocktailFallbackValues();
    registerFallbackValue(
      const FitsWriteHeader(
        exposureTime: 1.0,
        captureTimestamp: '2025-01-01T00:00:00Z',
        frameType: 'Light',
      ),
    );
  });

  test('a capture folder of only spaces leaves the disk projection '
      'unconfigured', () async {
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        appSettingsProvider.overrideWith(_BlankFolderSettings.new),
      ],
    );
    addTearDown(container.dispose);

    final snapshot = await container.read(
      sequenceDiskProjectionProvider.future,
    );

    expect(snapshot.capturePathConfigured, isFalse);
  });

  test('a capture folder of only spaces saves a scratch frame, never a '
      'keeper under a blank path', () async {
    final backend = MockBackend();
    final events = StreamController<SkotiqEvent>.broadcast();
    addTearDown(events.close);
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    when(
      () => backend.polarAlignmentEvents,
    ).thenAnswer((_) => const Stream.empty());
    when(
      () => backend.getCameraCapabilities(any()),
    ).thenAnswer((_) async => null);
    when(
      () => backend.cameraStartExposure(
        deviceId: any(named: 'deviceId'),
        exposureTime: any(named: 'exposureTime'),
        frameType: any(named: 'frameType'),
        gain: any(named: 'gain'),
        offset: any(named: 'offset'),
        binX: any(named: 'binX'),
        binY: any(named: 'binY'),
      ),
    ).thenAnswer((_) async {
      events.add(
        ffiWireEvent(
          const bridge.EventPayload.imaging(
            bridge.ImagingEvent.exposureComplete(success: true),
          ),
          timestamp: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    });
    when(() => backend.cameraGetLastImage(any())).thenAnswer(
      (_) async => CapturedImageResult(
        width: 10,
        height: 10,
        displayData: List<int>.filled(400, 128),
        histogram: List<int>.filled(256, 1),
        stats: const ImageStatsResult(
          min: 0,
          max: 65535,
          mean: 5000,
          median: 4800,
          stdDev: 500,
          hfr: 2.5,
          starCount: 80,
        ),
        exposureTime: 1,
        timestamp: '2025-01-15T22:30:00Z',
        isColor: false,
      ),
    );
    when(
      () => backend.saveFitsFromLastCapture(
        deviceId: any(named: 'deviceId'),
        filePath: any(named: 'filePath'),
        headerData: any(named: 'headerData'),
        keepCameraFile: any(named: 'keepCameraFile'),
      ),
    ).thenAnswer((i) async => i.namedArguments[#filePath] as String);
    when(
      () => backend.saveScratchFrameFromLastCapture(
        deviceId: any(named: 'deviceId'),
        name: any(named: 'name'),
        headerData: any(named: 'headerData'),
      ),
    ).thenAnswer((i) async => '/scratch/${i.namedArguments[#name]}');

    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith((ref) => _Backend(ref, backend)),
        appSettingsProvider.overrideWith(_BlankFolderSettings.new),
        cameraStateProvider.overrideWith((ref) {
          final notifier = CameraStateNotifier(ref);
          notifier.setConnecting('cam', 'Camera');
          notifier.setConnected();
          return notifier;
        }),
        scienceProcessingServiceProvider.overrideWith(_NoOpScience.new),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.future);

    final result = await container
        .read(imagingServiceProvider)
        .captureImage(
          settings: const ExposureSettings(
            exposureTime: 1,
            gain: 100,
            offset: 10,
          ),
        );

    expect(result?.filePath, startsWith('/scratch/capture_'));
    verifyNever(
      () => backend.saveFitsFromLastCapture(
        deviceId: any(named: 'deviceId'),
        filePath: any(named: 'filePath'),
        headerData: any(named: 'headerData'),
        keepCameraFile: any(named: 'keepCameraFile'),
      ),
    );
  });
}
