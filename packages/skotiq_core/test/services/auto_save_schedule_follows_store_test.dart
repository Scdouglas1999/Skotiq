/// A running host follows a backup schedule written into its settings store by
/// a linked client or a script, without a restart, and an unrelated settings
/// write leaves the running timers alone.
library;

import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/src/providers/auto_save_service.dart';
import 'package:skotiq_core/src/services/backup_service.dart';
import 'package:skotiq_core/src/services/sequence_repository.dart';

class _MockSequenceRepository extends Mock implements SequenceRepository {}

class _MockBackupService extends Mock implements BackupService {}

/// What the host's settings-store route does after it writes rows.
void _announce(ProviderContainer container, Set<String> keys) {
  container.read(settingsStoreRevisionProvider.notifier).state++;
  container.read(settingsRowChangesProvider).announce(keys);
}

void main() {
  test('a backup schedule written to the store applies without a restart, '
      'and an unrelated write changes nothing', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AutoSaveService(
      sequenceRepository: _MockSequenceRepository(),
      backupService: _MockBackupService(),
    );
    addTearDown(service.dispose);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        autoSaveServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    final dao = SettingsDao(db);
    await dao.setSettings({'autosave.backup_enabled': 'false'});

    // The host reads the lifecycle once at startup and never again.
    await container.read(autoSaveLifecycleProvider.future);
    expect(service.config.backupInterval, const Duration(hours: 24));

    final before = service.config;
    await dao.setSetting('telescope.unrelated', 'x');
    _announce(container, {'telescope.unrelated'});
    await pumpEventQueue();
    expect(identical(service.config, before), isTrue);

    await dao.setSettings({
      'autosave.backup_interval_hours': '7',
      'autosave.max_backups': '3',
    });
    _announce(container, {
      'autosave.backup_interval_hours',
      'autosave.max_backups',
    });
    await pumpEventQueue();

    expect(service.config.backupInterval, const Duration(hours: 7));
    expect(service.config.maxBackups, 3);
    expect(service.config.backupEnabled, isFalse);
  });

  group('adoptStoredConfig', () {
    late _MockBackupService backups;

    setUp(() {
      backups = _MockBackupService();
      when(() => backups.autoSaveBackup()).thenAnswer(
        (_) async => BackupResult(success: true, timestamp: DateTime.now()),
      );
      when(() => backups.listBackups()).thenAnswer((_) async => const []);
    });

    AutoSaveService service() => AutoSaveService(
      sequenceRepository: _MockSequenceRepository(),
      backupService: backups,
    );

    test('the same schedule keeps the backup timer where it was', () {
      fakeAsync((async) {
        final autoSave = service();
        const config = AutoSaveConfig(backupInterval: Duration(hours: 4));
        autoSave.start(config, DateTime.now());
        async.elapse(const Duration(hours: 1));
        autoSave.adoptStoredConfig(
          const AutoSaveConfig(backupInterval: Duration(hours: 4)),
        );
        async.elapse(const Duration(hours: 2, minutes: 59));
        verifyNever(() => backups.autoSaveBackup());
        async.elapse(const Duration(minutes: 1));
        verify(() => backups.autoSaveBackup()).called(1);
        autoSave.dispose();
      });
    });

    test('a new interval re-arms the backup timer from now', () {
      fakeAsync((async) {
        final autoSave = service();
        autoSave.start(
          const AutoSaveConfig(backupInterval: Duration(hours: 4)),
          DateTime.now(),
        );
        async.elapse(const Duration(hours: 1));
        autoSave.adoptStoredConfig(
          const AutoSaveConfig(backupInterval: Duration(hours: 2)),
        );
        async.elapse(const Duration(hours: 1, minutes: 59));
        verifyNever(() => backups.autoSaveBackup());
        async.elapse(const Duration(minutes: 1));
        verify(() => backups.autoSaveBackup()).called(1);
        autoSave.dispose();
      });
    });

    test('turning backups off stops them', () {
      fakeAsync((async) {
        final autoSave = service();
        autoSave.start(
          const AutoSaveConfig(backupInterval: Duration(hours: 1)),
          DateTime.now(),
        );
        autoSave.adoptStoredConfig(
          const AutoSaveConfig(
            backupInterval: Duration(hours: 1),
            backupEnabled: false,
          ),
        );
        async.elapse(const Duration(hours: 3));
        verifyNever(() => backups.autoSaveBackup());
        autoSave.dispose();
      });
    });
  });
}
