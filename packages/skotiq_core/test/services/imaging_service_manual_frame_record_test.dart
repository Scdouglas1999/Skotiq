// A manual keeper is recorded as a run's frame is: a dark or bias joins the
// dark library, and the row names the side of the pier it was taken on.

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart';
import 'package:skotiq_core/src/models/equipment/equipment_models.dart';
import 'package:skotiq_core/src/models/imaging/imaging_models.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/capture_preview_loader_provider.dart';
import 'package:skotiq_core/src/providers/dark_library_provider.dart';
import 'package:skotiq_core/src/providers/database_provider.dart';
import 'package:skotiq_core/src/providers/equipment_provider.dart';
import 'package:skotiq_core/src/providers/imaging_service_providers.dart';
import 'package:skotiq_core/src/providers/science/science_processing_service_provider.dart';
import 'package:skotiq_core/src/providers/settings_provider.dart';
import 'package:skotiq_core/src/services/capture_preview_loader.dart';
import 'package:skotiq_core/src/services/science/science_processing_service.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';

import '../harness/event_wire.dart';
import '../harness/in_memory_database.dart';
import '../mocks/mock_backend.dart';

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

class _NoOpPreview implements CapturePreviewPublisher {
  @override
  void cancelPending() {}

  @override
  void publish(
    CapturedImageData preview,
    String deviceId, {
    bool loadRaw = true,
  }) {}
}

class _Backend extends BackendNotifier {
  _Backend(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

class _Mount extends StateNotifier<MountState> implements MountStateNotifier {
  _Mount(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings extends AppSettingsNotifier {
  _Settings(this.output);

  final String output;

  @override
  Future<AppSettingsState> build() async =>
      AppSettingsState(imageOutputPath: output);
}

void main() {
  late MockBackend backend;
  late StreamController<SkotiqEvent> events;
  late Directory output;

  setUpAll(() {
    registerMocktailFallbackValues();
    registerFallbackValue(
      const FitsWriteHeader(
        exposureTime: 1.0,
        captureTimestamp: '2026-01-01T00:00:00Z',
        frameType: 'Light',
      ),
    );
  });

  setUp(() {
    output = Directory.systemTemp.createTempSync('manual_frame_record');
    backend = MockBackend();
    events = StreamController<SkotiqEvent>.broadcast();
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
      (_) async => const CapturedImageResult(
        width: 8,
        height: 8,
        displayData: [],
        histogram: [],
        stats: ImageStatsResult(
          min: 100,
          max: 20000,
          mean: 5000,
          median: 4800,
          stdDev: 500,
          hfr: 2.5,
          starCount: 80,
        ),
        timestamp: '2026-01-15T22:30:00Z',
        exposureTime: 60,
      ),
    );
    when(
      () => backend.saveFitsFromLastCapture(
        deviceId: any(named: 'deviceId'),
        filePath: any(named: 'filePath'),
        headerData: any(named: 'headerData'),
        keepCameraFile: any(named: 'keepCameraFile'),
      ),
    ).thenAnswer(
      (invocation) async => invocation.namedArguments[#filePath] as String,
    );
  });

  tearDown(() async {
    await events.close();
    output.deleteSync(recursive: true);
  });

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith((ref) => _Backend(ref, backend)),
        appSettingsProvider.overrideWith(() => _Settings(output.path)),
        cameraStateProvider.overrideWith((ref) {
          final notifier = CameraStateNotifier(ref);
          notifier.setConnecting('cam', 'Camera');
          notifier.setConnected();
          return notifier;
        }),
        mountStateProvider.overrideWith(
          (ref) => _Mount(
            const MountState(
              connectionState: DeviceConnectionState.connected,
              sideOfPier: PierSide.west,
            ),
          ),
        ),
        capturePreviewPublisherProvider.overrideWithValue(_NoOpPreview()),
        scienceProcessingServiceProvider.overrideWith(_NoOpScience.new),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<void> capture(ProviderContainer c, FrameType type) async {
    await c.read(appSettingsProvider.future);
    final result = await c
        .read(imagingServiceProvider)
        .captureImage(
          settings: ExposureSettings(
            exposureTime: 60,
            gain: 100,
            offset: 10,
            frameType: type,
          ),
        );
    expect(result, isNotNull);
  }

  test('a manual dark joins the dark library', () async {
    final c = container();
    await capture(c, FrameType.dark);
    final rows = await c.read(imagesDaoProvider).getAllImages();
    expect(rows.single.frameType, 'dark');
    final darks = await c.read(darkLibraryServiceProvider).getAllEntries();
    expect(darks.map((d) => (d.filePath, d.frameType, d.exposureTime)), [
      (rows.single.filePath, 'dark', 60.0),
    ]);
  });

  test('a manual light names the side of the pier it was taken on', () async {
    final c = container();
    await capture(c, FrameType.light);
    final rows = await c.read(imagesDaoProvider).getAllImages();
    expect(rows.single.pierSide, 'West');
    expect(await c.read(darkLibraryServiceProvider).getAllEntries(), isEmpty);
  });

  test('a manual frame row records no sky background or noise it did not '
      'measure', () async {
    final c = container();
    await capture(c, FrameType.light);
    final row = (await c.read(imagesDaoProvider).getAllImages()).single;
    expect(row.background, isNull);
    expect(row.noise, isNull);
  });
}
