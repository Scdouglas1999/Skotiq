// Undo of a profile delete gives the profile back as it was, default and
// active flags included, on this machine and on a linked client alike.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/equipment/profile_actions.dart';
import 'package:skotiq_app/screens/equipment/utils/profile_mutation_epoch.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

class _RecordingWriter implements ProfileWriter {
  final saved = <EquipmentProfileModel>[];
  final calls = <String>[];

  @override
  Future<int> saveProfile(EquipmentProfileModel profile) async {
    saved.add(profile);
    return 11;
  }

  @override
  Future<void> setDefaultProfile(
    int? profileId, {
    bool makeActive = true,
  }) async =>
      calls.add('default $profileId makeActive $makeActive');

  @override
  Future<void> setActiveProfile(int profileId) async =>
      calls.add('active $profileId');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<_RecordingWriter> undo(
    WidgetTester tester,
    EquipmentProfileModel deleted, {
    required bool linked,
  }) async {
    final writer = _RecordingWriter();
    final container = ProviderContainer(
      overrides: [
        isRemoteModeProvider.overrideWithValue(linked),
        profileServiceProvider.overrideWith(
          (ref) => ProfileService(
            store: LocalProfileStore(_NoDao()),
            beginAuthority: () => ref.container.backendScopes().begin(),
            profiles: () => writer,
            autoConnectOnStartup: () async => false,
            deviceService: () => throw UnimplementedError(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          scaffoldMessengerKey: messengerKey,
          home: const Scaffold(body: SizedBox()),
        ),
      ),
    );

    await restoreDeletedProfile(
      deleted,
      container: container,
      messenger: messengerKey.currentState!,
      l10n: SkotiqLocalizations(const Locale('en')),
      epochAtDelete: container.read(profileMutationEpochProvider),
      deletedOn: container.backendScopes().begin(),
    );
    await tester.pump();
    return writer;
  }

  const rig = EquipmentProfileModel(
    id: 7,
    name: 'My First Rig',
    description: 'Esprit 100ED',
    focalLength: 550,
    isDefault: true,
    isActive: true,
  );

  for (final linked in [false, true]) {
    final where = linked ? 'a linked client' : 'this machine';

    testWidgets('on $where the default profile comes back as the default',
        (tester) async {
      final writer = await undo(tester, rig, linked: linked);

      expect(writer.saved.single.name, 'My First Rig');
      expect(writer.saved.single.description, 'Esprit 100ED');
      expect(writer.saved.single.id, isNull);
      expect(writer.calls, ['default 11 makeActive true']);
      expect(find.text('Profile restored'), findsOneWidget);
    });

    testWidgets(
        'on $where a default profile that was not active is set default '
        'without asking to activate it', (tester) async {
      final writer = await undo(
        tester,
        rig.copyWith(isActive: false),
        linked: linked,
      );

      expect(writer.calls, ['default 11 makeActive false']);
    });

    testWidgets('on $where an active profile comes back active',
        (tester) async {
      final writer = await undo(
        tester,
        rig.copyWith(isDefault: false),
        linked: linked,
      );

      expect(writer.calls, ['active 11']);
    });
  }
}

class _NoDao implements EquipmentProfilesDao {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
