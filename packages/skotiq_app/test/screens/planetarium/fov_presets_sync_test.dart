import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skotiq_app/screens/planetarium/fov_presets_sync_service.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart' show StoreSettings;
import 'package:skotiq_planetarium/skotiq_planetarium.dart';

FovPreset _preset(String id) => FovPreset(
      id: id,
      name: 'Rig $id',
      focalLengthMm: 530,
      sensorWidthMm: 23.5,
      sensorHeightMm: 15.7,
      pixelSizeMicrons: 3.76,
    );

String _saved(List<String> ids) => FovPresetsState(
      presets: [for (final id in ids) _preset(id)],
      activeId: ids.first,
    ).toJsonString();

Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late SkotiqDatabase database;
  late ProviderContainer container;

  setUp(() {
    database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
  });

  tearDown(() async {
    container.dispose();
    await database.close();
  });

  List<String> ids() =>
      [for (final p in container.read(fovPresetsProvider).presets) p.id];

  Future<String?> row() =>
      database.settingsDao.readRows([StoreSettings.planetariumFovPresets]).then(
        (rows) => rows[StoreSettings.planetariumFovPresets.key],
      );

  test('presets kept in SharedPreferences move into the setting once',
      () async {
    SharedPreferences.setMockInitialValues(
      {
        fovPresetsPreferencesKey: _saved(['a', 'b'])
      },
    );
    container.read(fovPresetsSyncProvider);
    await _settle();

    expect(ids(), ['a', 'b']);
    expect(await row(), _saved(['a', 'b']));
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString(fovPresetsPreferencesKey), isNull);
  });

  test('a stored row wins and SharedPreferences is left alone', () async {
    SharedPreferences.setMockInitialValues(
      {
        fovPresetsPreferencesKey: _saved(['old'])
      },
    );
    await database.settingsDao
        .write(StoreSettings.planetariumFovPresets, _saved(['new']));
    container.read(fovPresetsSyncProvider);
    await _settle();

    expect(ids(), ['new']);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString(fovPresetsPreferencesKey), _saved(['old']));
  });

  test('edits after hydration are stored', () async {
    SharedPreferences.setMockInitialValues({});
    container.read(fovPresetsSyncProvider);
    await _settle();
    container.read(fovPresetsProvider.notifier).add(_preset('c'));
    await _settle();

    expect(await row(), contains('"c"'));
  });
  test('a preset added before hydration finishes is kept with the saved ones',
      () async {
    SharedPreferences.setMockInitialValues({});
    await database.settingsDao
        .write(StoreSettings.planetariumFovPresets, _saved(['a', 'b']));
    container.read(fovPresetsSyncProvider);
    container.read(fovPresetsProvider.notifier).add(_preset('early'));
    await _settle();

    expect(ids(), ['a', 'b', 'early']);
    expect(container.read(fovPresetsProvider).activeId, 'early');
    final stored = FovPresetsState.fromJsonString((await row())!);
    expect([for (final p in stored.presets) p.id], ['a', 'b', 'early']);
  });

  test('a preset added before hydration is stored when nothing was saved',
      () async {
    SharedPreferences.setMockInitialValues({});
    container.read(fovPresetsSyncProvider);
    container.read(fovPresetsProvider.notifier).add(_preset('first'));
    await _settle();

    expect(await row(), contains('"first"'));
  });
}
