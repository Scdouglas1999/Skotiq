// Undo of a profile delete on this machine: the real notifier and DAO write the
// profile back with every field, and its default and active flags.

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/src/models/equipment_profile.dart'
    as remote_profile;

class _MockFfiBackend extends Mock implements FfiBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbackValue(
      const remote_profile.EquipmentProfile(id: '0', name: 'fallback'),
    );
  });

  late SkotiqDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    final backend = _MockFfiBackend();
    when(
      () => backend.eventStream,
    ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
    when(() => backend.setActiveProfile(any())).thenAnswer((_) async {});
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        backendProvider.overrideWith(
          (ref) => _FixedBackendNotifier(ref, backend),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<EquipmentProfileModel> deleteAndRestore(
    EquipmentProfileModel profile,
  ) async {
    final dao = container.read(equipmentProfilesDaoProvider);
    await dao.createProfile(
      const EquipmentProfileModel(name: 'Other rig').toCompanion(),
    );
    final id = await dao.createProfile(profile.toCompanion());
    if (profile.isActive) await dao.setActiveProfile(id);
    if (profile.isDefault) {
      await dao.setDefaultProfile(id, makeActive: profile.isActive);
    }
    final deleted = (await container.read(
      equipmentProfilesProvider.future,
    )).profiles.singleWhere((p) => p.id == id);

    await container.read(equipmentProfilesProvider.notifier).deleteProfile(id);
    final restoredId = await container
        .read(profileServiceProvider)
        .restoreDeleted(deleted);

    return (await dao.getProfileById(restoredId))!.toModel();
  }

  const rig = EquipmentProfileModel(
    name: 'My First Rig',
    description: 'Esprit 100ED',
    focalLength: 550,
    aperture: 100,
    filterNames: ['L', 'R', 'G', 'B'],
    defaultGain: 120,
  );

  test('every field comes back', () async {
    final restored = await deleteAndRestore(rig);

    expect(restored.name, rig.name);
    expect(restored.description, rig.description);
    expect(restored.focalLength, rig.focalLength);
    expect(restored.aperture, rig.aperture);
    expect(restored.filterNames, rig.filterNames);
    expect(restored.defaultGain, rig.defaultGain);
  });

  test(
    'the default and active profile comes back default and active',
    () async {
      final restored = await deleteAndRestore(
        rig.copyWith(isDefault: true, isActive: true),
      );

      expect(restored.isDefault, isTrue);
      expect(restored.isActive, isTrue);
    },
  );

  test('a default that was not active comes back default only', () async {
    final restored = await deleteAndRestore(rig.copyWith(isDefault: true));

    expect(restored.isDefault, isTrue);
    expect(restored.isActive, isFalse);
  });
}
