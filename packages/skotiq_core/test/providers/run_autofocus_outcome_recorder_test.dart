import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/src/backend/host_place.dart';
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart';
import 'package:skotiq_core/src/models/equipment_profile_model.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/database_provider.dart';
import 'package:skotiq_core/src/providers/predictive_af_service_providers.dart';
import 'package:skotiq_core/src/providers/profiles_provider.dart';
import 'package:skotiq_core/src/providers/temperature_focus_model_provider.dart';

import '../harness/in_memory_database.dart';
import '../mocks/mock_backend.dart';

class _LinkedBackend extends MockBackend implements PlacedBackend {
  @override
  HostPlace get place => HostPlace.linked;
}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend initial) : super() {
    state = initial;
  }
}

SkotiqEvent _finished(Map<String, Object?> value) => SkotiqEvent(
  timestamp: DateTime.now().millisecondsSinceEpoch,
  severity: EventSeverity.info,
  category: EventCategory.equipment,
  eventType: 'PropertyChanged',
  data: {
    'device_type': 'focuser',
    'device_id': 'native:zwo_eaf:0',
    'property': 'AutofocusFinished',
    'value': jsonEncode(value),
  },
);

Map<String, Object?> _found({
  bool inRun = true,
  String status = 'Success',
  String? filter = 'L',
}) => {
  'status': status,
  'message': null,
  'in_run': inRun,
  'result': {
    'best_position': 25075,
    'best_hfr': 2.4,
    'temperature_celsius': 6.5,
    'filter_name': ?filter,
  },
};

Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late StreamController<SkotiqEvent> events;
  late ProviderContainer container;
  late int profileId;
  var linked = false;

  setUp(() async {
    events = StreamController<SkotiqEvent>.broadcast();
    final backend = linked ? _LinkedBackend() : MockBackend();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith(
          (ref) => _FixedBackendNotifier(ref, backend),
        ),
        activeEquipmentProfileProvider.overrideWith(
          (ref) => EquipmentProfileModel(id: profileId, name: 'Rig'),
        ),
      ],
    );
    profileId = await container
        .read(databaseProvider)
        .into(container.read(databaseProvider).equipmentProfiles)
        .insert(EquipmentProfilesCompanion.insert(name: 'Rig'));
    container.read(runAutofocusOutcomeRecorderProvider);
  });

  tearDown(() async {
    container.dispose();
    await events.close();
  });

  test(
    "a focus a run's autofocus finds joins the filter it was measured through",
    () async {
      await _settle();
      events.add(_finished(_found()));
      await _settle();

      final model = await container
          .read(predictiveAfServiceProvider)
          .getModel(equipmentProfileId: profileId, filterName: 'L');
      expect(model, isNotNull);
      expect(model!.samples.single.focusPosition, 25075);
      expect(model.samples.single.temperatureCelsius, 6.5);
      expect(model.samples.single.hfr, 2.4);
      expect(container.read(autofocusOutcomesRecordedProvider), 1);
    },
  );

  test('a sweep outside a run, a missed focus and a result without its '
      'filter are not recorded here', () async {
    await _settle();
    events
      ..add(_finished(_found(inRun: false)))
      ..add(_finished(_found(status: 'Failure')))
      ..add(_finished(_found(filter: null)));
    await _settle();

    final models = await container
        .read(predictiveAfServiceProvider)
        .listModels(equipmentProfileId: profileId);
    expect(models, isEmpty);
    expect(container.read(autofocusOutcomesRecordedProvider), 0);
  });

  group('in a window linked to another rig', () {
    setUpAll(() => linked = true);
    tearDownAll(() => linked = false);

    test('records nothing: the host records its own', () async {
      await _settle();
      events.add(_finished(_found()));
      await _settle();

      final models = await container
          .read(predictiveAfServiceProvider)
          .listModels(equipmentProfileId: profileId);
      expect(models, isEmpty);
    });
  });
}
