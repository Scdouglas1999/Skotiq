// A client that is not linked to its imaging host exports, imports and adds
// none of its own machine's profiles or targets as the host's, counts no
// target progress and builds no calibration backlog from its own frames. A
// phone keeps its own target library for browsing without a rig.

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';

class _PinnedBackend extends BackendNotifier {
  _PinnedBackend(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

Future<ProviderContainer> _unlinked(LaunchRole role) async {
  final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  await db.equipmentProfilesDao.createProfile(
    EquipmentProfilesCompanion.insert(name: 'Backyard Rig'),
  );
  await db
      .into(db.targets)
      .insert(TargetsCompanion.insert(name: 'M31', ra: 0.7, dec: 41.3));
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      launchRoleProvider.overrideWithValue(role),
      backendProvider.overrideWith(
        (ref) => _PinnedBackend(ref, DisconnectedBackend()),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  for (final role in [LaunchRole.linkedClient, LaunchRole.mobile]) {
    group('a ${role.name} client before its link', () {
      test('exports none of its own profiles as the host\'s', () async {
        final c = await _unlinked(role);
        await expectLater(
          c.read(profileServiceProvider).exportAllProfilesToJson(),
          throwsA(isA<HostNotLinkedException>()),
        );
      });

      test('counts no target progress from its own frames', () async {
        final c = await _unlinked(role);
        final sub = c.listen(targetProgressProvider(1), (_, _) {});
        addTearDown(sub.close);
        await expectLater(
          c.read(targetProgressProvider(1).future),
          throwsA(isA<HostNotLinkedException>()),
        );
      });

      test('builds no calibration backlog from its own frames', () async {
        final c = await _unlinked(role);
        expect(c.read(calibrationBacklogProvider).remote, isTrue);
      });
    });
  }

  test('a --remote-host desktop before its link adds no target to its own '
      'library', () async {
    final c = await _unlinked(LaunchRole.linkedClient);
    await expectLater(
      c
          .read(targetLibraryServiceProvider)
          .createTarget(name: 'M42', raHours: 5.6, decDegrees: -5.4),
      throwsA(isA<HostNotLinkedException>()),
    );
  });

  test(
    'a phone before its link adds to and searches its own library',
    () async {
      final c = await _unlinked(LaunchRole.mobile);
      final library = c.read(targetLibraryServiceProvider);
      await library.createTarget(name: 'M42', raHours: 5.6, decDegrees: -5.4);
      expect([
        for (final t in await library.searchTargets('M')) t.name,
      ], unorderedEquals(['M31', 'M42']));
    },
  );
}
