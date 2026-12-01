// A client that is not linked to its imaging host changes none of its own
// machine's dark library or dark-library settings as the host's.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

class _PinnedBackend extends BackendNotifier {
  _PinnedBackend(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

typedef _Client = ({ProviderContainer container, SkotiqDatabase db});

Future<_Client> _unlinked(LaunchRole role) async {
  final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  await db.darkLibraryDao.addEntry(
    DarkLibraryCompanion.insert(
      filePath: '/darks/dark1.fits',
      exposureTime: 60.0,
      gain: const Value(100),
      offset: const Value(10),
      binX: const Value(1),
      binY: const Value(1),
    ),
  );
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
  return (container: container, db: db);
}

void main() {
  for (final role in [LaunchRole.linkedClient, LaunchRole.mobile]) {
    group('a ${role.name} client before its link', () {
      test('clears none of its own dark library', () async {
        final c = await _unlinked(role);
        await c.container
            .read(darkLibraryNotifierProvider.notifier)
            .clearLibrary();

        expect(await c.db.darkLibraryDao.getAllEntries(), hasLength(1));
        expect(
          c.container.read(darkLibraryNotifierProvider).errorMessage,
          isNotNull,
        );
      });

      test('writes no dark temperature tolerance of its own', () async {
        final c = await _unlinked(role);
        final before = await c.db.settingsDao.read(
          StoreSettings.darkTemperatureTolerance,
        );

        await expectLater(
          c.container
              .read(darkLibrarySettingsActionsProvider)
              .setTemperatureTolerance(before + 3),
          throwsA(isA<HostNotLinkedException>()),
        );
        expect(
          await c.db.settingsDao.read(StoreSettings.darkTemperatureTolerance),
          before,
        );
      });
    });
  }
}
