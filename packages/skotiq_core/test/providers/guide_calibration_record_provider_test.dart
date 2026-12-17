import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart';
import 'package:skotiq_core/src/models/phd2_models.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/database_provider.dart';
import 'package:skotiq_core/src/providers/equipment_provider.dart';
import 'package:skotiq_core/src/providers/guiding_provider.dart';
import 'package:skotiq_core/src/providers/site_and_calibration_records.dart';

import '../mocks/mock_backend.dart';

class TestBackendNotifier extends BackendNotifier {
  TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;
  late SkotiqDatabase database;
  late MockBackend backend;
  late StreamController<SkotiqEvent> events;

  setUpAll(registerMocktailFallbackValues);

  setUp(() {
    backend = MockBackend();
    events = StreamController<SkotiqEvent>.broadcast();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    when(
      () => backend.polarAlignmentEvents,
    ).thenAnswer((_) => const Stream.empty());
    database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        backendProvider.overrideWith(
          (ref) => TestBackendNotifier(ref, backend),
        ),
        databaseProvider.overrideWithValue(database),
      ],
    );
  });

  tearDown(() async {
    await events.close();
    container.dispose();
    await database.close();
  });

  SkotiqEvent guiding(String type) => SkotiqEvent(
    timestamp: DateTime.now().millisecondsSinceEpoch,
    severity: EventSeverity.info,
    category: EventCategory.guiding,
    eventType: type,
    data: const <String, dynamic>{},
  );

  test('a calibration Skotiq sees complete is recorded with the guide scale, '
      'and then has an age', () async {
    when(() => backend.guiderGetCalibration()).thenAnswer(
      (_) async => const Phd2CalibrationData(
        isCalibrated: true,
        rotationAngle: -141.6,
        raRate: 6.215,
        decRate: 6.631,
      ),
    );
    container.read(calibrationStateProvider);
    container.listen(guideCalibrationStandingProvider, (_, _) {});
    final guider = container.read(guiderStateProvider.notifier);
    guider.setConnecting('phd2_guider', 'PHD2');
    guider.setConnected();
    guider.setPixelScale(1.414);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    events.add(guiding('CalibrationComplete'));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final record = container.read(guideCalibrationRecordProvider)!;
    expect(record.raRate, 6.215);
    expect(record.pixelScale, 1.414);
    final standing = container.read(guideCalibrationStandingProvider)!;
    expect(standing.recorded, isTrue);
    expect(standing.age, isNotNull);
    expect(standing.differences, isEmpty);
  });

  test('a calibration that was never seen made reads as such', () async {
    when(() => backend.guiderGetCalibration()).thenAnswer(
      (_) async => const Phd2CalibrationData(
        isCalibrated: true,
        rotationAngle: 10,
        raRate: 7.26,
        decRate: 6.63,
      ),
    );
    container.read(calibrationStateProvider);
    container.listen(guideCalibrationStandingProvider, (_, _) {});
    final guider = container.read(guiderStateProvider.notifier);
    guider.setConnecting('phd2_guider', 'PHD2');
    guider.setConnected();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final standing = container.read(guideCalibrationStandingProvider)!;
    expect(standing.recorded, isFalse);
    expect(container.read(guideCalibrationRecordProvider), isNull);
  });
}
