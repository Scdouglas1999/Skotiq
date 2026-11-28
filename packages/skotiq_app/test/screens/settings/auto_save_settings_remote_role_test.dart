// Settings > Files & Storage > Automatic Backups belongs to the machine whose
// database is being backed up.
//
// `apps/desktop/lib/main.dart` starts `autoSaveLifecycleProvider` only when
// `remoteTarget == null` — the client ROLE — because backup files and the
// database belong to the host. The page's refusal was gated on
// `isRemoteModeProvider` instead, which answers the narrower question "is a
// connection open right now". The two disagree for the whole window before a
// client's first handshake and again after every drop, and in that window the
// page rendered the full editor: it wrote `autosave.*` into the client's own
// database, and watching the lifecycle provider from `build` started, from the
// settings screen, the very service the entry point had declined to start for
// this role.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/auto_save_settings.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_core/backend.dart';

import '../../harness/harness.dart';

class _MockSequenceRepository extends Mock implements SequenceRepository {}

class _MockBackupService extends Mock implements BackupService {}

class _MockNetworkBackend extends Mock implements NetworkBackend {}

/// The host's key/value store as a linked client reaches it.
class _HostStore extends Mock implements HostRigSettings {
  _HostStore({this.adminAccess = true});

  final bool adminAccess;
  final Map<String, String> rows = {'autosave.backup_interval_hours': '24'};
  final List<Map<String, String>> writes = [];

  @override
  Future<HostSettingsRows> getSettingsStore() async =>
      HostSettingsRows(Map.of(rows), adminAccess: adminAccess);

  @override
  Future<void> updateSettingsStore(
    Map<String, String> settings, {
    List<String> remove = const [],
  }) async {
    writes.add(Map.of(settings));
    rows.addAll(settings);
  }
}

AutoSaveService _service() {
  return AutoSaveService(
    sequenceRepository: _MockSequenceRepository(),
    backupService: _MockBackupService(),
    persistConfig: (config) async {},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AutoSaveService> pumpAs(
    WidgetTester tester, {
    required bool launchedAsClient,
    required bool connected,
    required SkotiqDatabase database,
  }) async {
    final service = _service();
    await pumpAppScreen(
      tester,
      const AutoSaveSettings(),
      database: database,
      extraOverrides: [
        autoSaveServiceProvider.overrideWithValue(service),
        launchRoleProvider.overrideWithValue(
            launchedAsClient ? LaunchRole.linkedClient : LaunchRole.hostGui),
        isRemoteModeProvider.overrideWithValue(connected),
      ],
    );
    return service;
  }

  testWidgets('a connected client is told where the schedule lives',
      (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);

    final service = await pumpAs(
      tester,
      launchedAsClient: false,
      connected: true,
      database: database,
    );

    expect(find.text('Configure on the host'), findsOneWidget);
    expect(find.text('Enable automatic backups'), findsNothing);
    service.dispose();
  });

  testWidgets(
      'a client that has not reached its rig yet is still that rig\'s client',
      (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);

    final service = await pumpAs(
      tester,
      launchedAsClient: true,
      connected: false,
      database: database,
    );

    expect(find.text('Configure on the host'), findsOneWidget);
    expect(
      find.text('Enable automatic backups'),
      findsNothing,
      reason: 'this process never starts the backup service at all',
    );
    expect(
      await SettingsDao(database).getSetting('autosave.backup_enabled'),
      isNull,
      reason: 'rendering the page must not seed the client\'s own schedule',
    );
    service.dispose();
  });

  testWidgets('the phone app is told where the schedule lives, linked or not',
      (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);

    final service = _service();
    await pumpAppScreen(
      tester,
      const AutoSaveSettings(),
      database: database,
      extraOverrides: [
        autoSaveServiceProvider.overrideWithValue(service),
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        isRemoteModeProvider.overrideWithValue(false),
      ],
    );

    expect(find.text('Configure on the host'), findsOneWidget);
    expect(find.text('Enable automatic backups'), findsNothing);
    // The host's backups are made and restored from a phone in Backup &
    // restore, so the page leads there instead of ending.
    expect(find.byKey(const ValueKey('autoSave.openBackups')), findsOneWidget);
    service.dispose();
  });

  testWidgets('a host launch keeps its own schedule editor', (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);

    final service = await pumpAs(
      tester,
      launchedAsClient: false,
      connected: false,
      database: database,
    );

    expect(find.text('Configure on the host'), findsNothing);
    expect(find.text('Enable automatic backups'), findsOneWidget);
    service.dispose();
  });

  Future<void> pumpLinked(
    WidgetTester tester,
    _HostStore host,
    SkotiqDatabase database,
  ) async {
    final remote = _MockNetworkBackend();
    when(() => remote.eventStream).thenAnswer((_) => const Stream.empty());
    final store = HostSettingsStore(host, () => const Stream.empty());
    addTearDown(store.dispose);
    final service = _service();
    addTearDown(service.dispose);
    await pumpAppScreen(
      tester,
      const AutoSaveSettings(),
      database: database,
      settle: false,
      extraOverrides: [
        autoSaveServiceProvider.overrideWithValue(service),
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        backendProvider.overrideWith((ref) => TestBackendNotifier(ref, remote)),
        hostSettingsStoreProvider.overrideWithValue(store),
      ],
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('a linked phone sets the backup schedule in the host rows',
      (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);
    final host = _HostStore();
    await pumpLinked(tester, host, database);

    final row = find.ancestor(
      of: find.text('Enable automatic backups'),
      matching: find.byType(SettingRow),
    );
    expect(row, findsOneWidget);
    final toggle = find.descendant(
      of: row,
      matching: find.byType(SettingsSwitch),
    );
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pump(SettingsSwitch.writeDelay);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(host.rows['autosave.backup_enabled'], 'false');
    expect(host.rows['autosave.backup_interval_hours'], '24');
    expect(host.rows.containsKey('autosave.sequence_enabled'), isFalse,
        reason: 'only the backup half of the schedule is the host\'s here');
    expect(
      await SettingsDao(database).getSetting('autosave.backup_enabled'),
      isNull,
      reason: 'nothing is saved in the phone database',
    );
    expect(find.byKey(const ValueKey('autoSave.openBackups')), findsOneWidget);
  });

  testWidgets('a control-scope phone sees the host schedule read-only',
      (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);
    final host = _HostStore(adminAccess: false);
    await pumpLinked(tester, host, database);

    expect(find.text('Enable automatic backups'), findsOneWidget);
    expect(find.byType(SettingsSwitch), findsNothing);
    expect(find.byKey(const ValueKey('adminOnly.notice')), findsWidgets);
  });

  Future<void> commitNumber(
      WidgetTester tester, String title, String text) async {
    final row = find.ancestor(
      of: find.text(title),
      matching: find.byType(SettingRow),
    );
    final field = find.descendant(of: row, matching: find.byType(TextField));
    await tester.ensureVisible(field);
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, text);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('each backup field saves only itself, so an earlier save stays',
      (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);
    final host = _HostStore();
    host.rows['autosave.max_backups'] = '7';
    await pumpLinked(tester, host, database);

    await commitNumber(tester, 'Backup interval', '6');
    expect(host.rows['autosave.backup_interval_hours'], '6');

    await commitNumber(tester, 'Maximum backups', '3');
    expect(host.rows['autosave.max_backups'], '3');
    expect(host.rows['autosave.backup_interval_hours'], '6',
        reason: 'saving the count must not send the interval read at open');

    await commitNumber(tester, 'Backup interval', '12');
    expect(host.rows['autosave.backup_interval_hours'], '12');
    expect(host.rows['autosave.max_backups'], '3');
    expect(host.writes.last.keys, ['autosave.backup_interval_hours'],
        reason: 'a save sends the one field that changed');
  });

  testWidgets('opening the page reads the host schedule again', (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);
    final host = _HostStore();
    final remote = _MockNetworkBackend();
    when(() => remote.eventStream).thenAnswer((_) => const Stream.empty());
    final store = HostSettingsStore(
      host,
      () => const Stream.empty(),
      minRefreshInterval: Duration.zero,
    );
    addTearDown(store.dispose);
    final service = _service();
    addTearDown(service.dispose);
    final open = ValueNotifier(true);
    addTearDown(open.dispose);
    await pumpAppScreen(
      tester,
      ValueListenableBuilder<bool>(
        valueListenable: open,
        builder: (_, isOpen, __) =>
            isOpen ? const AutoSaveSettings() : const SizedBox.shrink(),
      ),
      database: database,
      settle: false,
      extraOverrides: [
        autoSaveServiceProvider.overrideWithValue(service),
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        backendProvider.overrideWith((ref) => TestBackendNotifier(ref, remote)),
        hostSettingsStoreProvider.overrideWithValue(store),
      ],
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    expect(find.widgetWithText(TextField, '24'), findsOneWidget);

    open.value = false;
    await settle();
    host.rows['autosave.backup_interval_hours'] = '12';
    open.value = true;
    await settle();

    expect(find.widgetWithText(TextField, '12'), findsOneWidget,
        reason: 'the host holds 12 h now; the page must not show 24 h');
  });
}
