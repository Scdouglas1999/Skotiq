// A linked phone sets up where the imaging host sends alerts: the host's
// email, webhook and Telegram transports through its routes, write-only for
// their secrets, and which events go to each.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/notification_routing_settings.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/pump_app_screen.dart';

class _LoadedAppSettings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

class _MockNetworkBackend extends Mock implements NetworkBackend {}

class _HostStore extends Mock implements HostRigSettings {
  _HostStore({this.adminAccess = true});

  final bool adminAccess;
  final Map<String, String> rows = {};
  final writes = <Map<String, String>>[];

  @override
  Future<HostSettingsRows> getSettingsStore() async =>
      HostSettingsRows(Map.of(rows), adminAccess: adminAccess);

  @override
  Future<void> updateSettingsStore(
    Map<String, String> settings, {
    List<String> remove = const [],
  }) async {
    writes.add(settings);
    rows.addAll(settings);
  }
}

/// The host's notification routes.
class _HostTransports extends Mock implements HostNotifications {
  final Map<NotificationTransportKind, HostTransportConfig> transports = {
    NotificationTransportKind.email: HostTransportConfig(
      config: const EmailTransportConfig(
        smtpHost: 'smtp.example.com',
        fromAddress: 'rig@example.com',
        toAddress: 'me@example.com',
      ).toJson(),
      secretsSet: {SecretField.emailPassword},
    ),
    NotificationTransportKind.webhookGeneric: HostTransportConfig(
      config: const WebhookTransportConfig().toJson(),
      secretsSet: {
        SecretField.genericWebhookUrl,
        SecretField.genericWebhookHeaders,
      },
    ),
    NotificationTransportKind.telegram: HostTransportConfig(
      config: const TelegramTransportConfig(chatId: '42').toJson(),
      secretsSet: {SecretField.telegramBotToken},
    ),
    NotificationTransportKind.pushover: HostTransportConfig(
      config: const PushoverTransportConfig().toJson(),
      secretsSet: const {},
    ),
    NotificationTransportKind.discord: HostTransportConfig(
      config: const DiscordTransportConfig().toJson(),
      secretsSet: const {},
    ),
  };
  final updates = <({
    NotificationTransportKind kind,
    Map<String, dynamic> config,
    Map<String, String> secrets,
  })>[];
  final tested = <NotificationTransportKind>[];

  int reads = 0;

  /// While set, a read waits for it, as a read over the network does.
  Completer<void>? answer;

  @override
  Future<Map<NotificationTransportKind, HostTransportConfig>>
      getNotificationTransports() async {
    reads++;
    await answer?.future;
    return Map.of(transports);
  }

  @override
  Future<HostTransportConfig> updateNotificationTransport(
    NotificationTransportKind kind, {
    required Map<String, dynamic> config,
    required Map<String, String> secrets,
  }) async {
    updates.add((kind: kind, config: config, secrets: secrets));
    final previous = transports[kind]!;
    final set = {...previous.secretsSet};
    for (final MapEntry(:key, :value) in secrets.entries) {
      value.isEmpty ? set.remove(key) : set.add(key);
    }
    return transports[kind] = HostTransportConfig(
      config: config,
      secretsSet: set,
    );
  }

  @override
  Future<NotificationResult> testNotificationTransport(
    NotificationTransportKind kind,
  ) async {
    tested.add(kind);
    return NotificationResult.fail('smtp.example.com refused the login');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<
      ({
        _HostTransports host,
        SecretsStore phoneKeyring,
        _HostStore hostStore
      })> pumpLinked(
    WidgetTester tester, {
    bool adminAccess = true,
    Map<String, String> hostRows = const {},
  }) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final remote = _MockNetworkBackend();
    when(() => remote.eventStream).thenAnswer((_) => const Stream.empty());
    final hostStore = _HostStore(adminAccess: adminAccess)
      ..rows.addAll(hostRows);
    final store = HostSettingsStore(hostStore, () => const Stream.empty());
    addTearDown(store.dispose);
    final host = _HostTransports();
    final phoneKeyring = SecretsStore(InMemorySecureKeyValueStore());
    await pumpAppScreen(
      tester,
      const SingleChildScrollView(child: NotificationRoutingSettings()),
      settle: false,
      extraOverrides: [
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        backendProvider.overrideWith((ref) => TestBackendNotifier(ref, remote)),
        hostSettingsStoreProvider.overrideWithValue(store),
        linkedHostNotificationsProvider.overrideWithValue(host),
        notificationTransportConfigsProvider.overrideWith(
          (ref) => linkedNotificationTransportConfigs(host),
        ),
        secretsStoreProvider.overrideWithValue(phoneKeyring),
        appSettingsProvider.overrideWith(_LoadedAppSettings.new),
        remoteHomeAssistantHostSettingsProvider.overrideWith(
          (ref) async => null,
        ),
      ],
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return (host: host, phoneKeyring: phoneKeyring, hostStore: hostStore);
  }

  Finder rowNamed(String title) => find.ancestor(
        of: find.text(title),
        matching: find.byType(SettingRow),
      );

  Future<void> tapIn(WidgetTester tester, Finder row, String label) async {
    final button = find.descendant(
      of: row,
      matching: find.widgetWithText(SkotiqButton, label),
    );
    await tester.ensureVisible(button);
    await tester.tap(button);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets(
      'an admin-linked phone saves the host email settings without '
      'ever reading the password', (tester) async {
    final linked = await pumpLinked(tester);

    expect(find.text('Set up on the imaging computer'), findsNothing);
    final hostField = find.descendant(
      of: rowNamed('SMTP host'),
      matching: find.byType(TextField),
    );
    expect(
      tester.widget<TextField>(hostField).controller!.text,
      'smtp.example.com',
    );
    expect(find.text('•••••••• (stored securely)'), findsWidgets);

    await tester.enterText(hostField, 'smtp2.example.com');
    await tapIn(tester, rowNamed('Save SMTP settings'), 'Save');

    final first = linked.host.updates.single;
    expect(first.kind, NotificationTransportKind.email);
    expect(first.config['smtpHost'], 'smtp2.example.com');
    expect(first.config['password'], '');
    expect(first.secrets, isEmpty, reason: 'the password was left as it was');

    final password = rowNamed('Password');
    await tapIn(tester, password, 'Replace');
    await tester.enterText(
      find.descendant(of: password, matching: find.byType(TextField)),
      'new-pass',
    );
    await tapIn(tester, rowNamed('Save SMTP settings'), 'Save');
    expect(linked.host.updates.last.secrets, {
      SecretField.emailPassword: 'new-pass',
    });

    expect(
      await linked.phoneKeyring.read(SecretField.emailPassword),
      '',
      reason: 'nothing is kept in the phone keyring',
    );
  });

  testWidgets(
      'the webhook address and headers stay on the host unless '
      'replaced', (tester) async {
    final linked = await pumpLinked(tester);

    final body = find.descendant(
      of: rowNamed('Body template'),
      matching: find.byType(TextField),
    );
    await tester.enterText(body, '{"text":"\${title}"}');
    await tapIn(tester, rowNamed('Save webhook config'), 'Save');

    final update = linked.host.updates.single;
    expect(update.kind, NotificationTransportKind.webhookGeneric);
    expect(update.config['bodyTemplate'], '{"text":"\${title}"}');
    expect(update.secrets, isEmpty);
    expect(jsonEncode(update.config), isNot(contains(credentialSetMarker)));
  });

  testWidgets(
      'an admin-linked phone saves the host Pushover and Discord settings '
      'and leaves their secrets on the host', (tester) async {
    final linked = await pumpLinked(tester);

    await tester.enterText(
      find.descendant(
        of: rowNamed('Device (optional)'),
        matching: find.byType(TextField),
      ),
      'rig-phone',
    );
    await tapIn(tester, rowNamed('Save Pushover config'), 'Save');
    final pushover = linked.host.updates.single;
    expect(pushover.kind, NotificationTransportKind.pushover);
    expect(pushover.config['device'], 'rig-phone');
    expect(pushover.secrets, isEmpty);

    await tester.enterText(
      find.descendant(
        of: rowNamed('Username override'),
        matching: find.byType(TextField),
      ),
      'Skotiq rig',
    );
    await tapIn(tester, rowNamed('Save Discord config'), 'Save');
    final discord = linked.host.updates.last;
    expect(discord.kind, NotificationTransportKind.discord);
    expect(discord.config['username'], 'Skotiq rig');
    expect(discord.secrets, isEmpty);
    expect(jsonEncode(discord.config), isNot(contains(credentialSetMarker)));
  });

  testWidgets('a test send runs on the host and says what it answered', (
    tester,
  ) async {
    final linked = await pumpLinked(tester);

    await tapIn(tester, rowNamed('Test email'), 'Send test');

    expect(linked.host.tested, [NotificationTransportKind.email]);
    expect(
      find.textContaining('smtp.example.com refused the login'),
      findsOneWidget,
    );
  });

  testWidgets('the events say which transports the host has set up', (
    tester,
  ) async {
    await pumpLinked(tester);

    expect(find.text('Send alerts'), findsOneWidget);
    // Telegram has its bot token and chat on the host; Discord has neither.
    final configured = ProviderScope.containerOf(
      tester.element(find.byType(NotificationRoutingSettings)),
    ).read(configuredNotificationTransportsProvider);
    expect(
      configured,
      containsAll([
        NotificationTransportKind.email,
        NotificationTransportKind.webhookGeneric,
        NotificationTransportKind.telegram,
      ]),
    );
    expect(configured, isNot(contains(NotificationTransportKind.discord)));
  });

  testWidgets('a control-scope phone is told where they are set', (
    tester,
  ) async {
    final linked = await pumpLinked(tester, adminAccess: false);

    expect(
      find.text('Email, webhook, Telegram, Discord and Pushover'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('adminOnly.notice')), findsWidgets);
    expect(find.text('SMTP host'), findsNothing);
    expect(find.text('Send alerts'), findsNothing);
    expect(linked.host.reads, 0);
  });

  testWidgets('the phone never moves a secret out of the host settings rows', (
    tester,
  ) async {
    // A row as a build older than the keyring left it on the host, with the
    // password inline.
    final oldEmail = jsonEncode({
      ...const EmailTransportConfig(smtpHost: 'smtp.example.com').toJson(),
      'password': 'inline-pass',
    });
    final linked = await pumpLinked(
      tester,
      hostRows: {'notification_transport_email': oldEmail},
    );

    expect(find.text('Send alerts'), findsOneWidget);
    expect(linked.hostStore.writes, isEmpty);
    expect(linked.hostStore.rows['notification_transport_email'], oldEmail);
    expect(await linked.phoneKeyring.read(SecretField.emailPassword), '');
  });

  testWidgets('a routing edit is saved in the host rows', (tester) async {
    final linked = await pumpLinked(tester);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NotificationRoutingSettings)),
    );
    await container
        .read(notificationRoutingMatrixProvider.notifier)
        .setEnabled(false);
    await tester.pump(const Duration(milliseconds: 50));

    final written = linked.hostStore.rows['notification_routing_matrix'];
    expect(written, isNotNull);
    expect(
      NotificationRoutingMatrix.fromJson(
        jsonDecode(written!) as Map<String, dynamic>,
      ).enabled,
      isFalse,
    );
  });

  testWidgets(
      'reading the host transports again keeps every section on screen, '
      'so a save does not jump the page', (tester) async {
    final linked = await pumpLinked(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(NotificationRoutingSettings)),
    );
    final telegramTop = tester.getTopLeft(find.text('Bot token')).dy;
    final reads = linked.host.reads;

    // What the host's announcement of a transport save does on a link.
    linked.host.answer = Completer<void>();
    container.invalidate(notificationTransportConfigsProvider);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('SMTP host'), findsOneWidget);
    expect(find.text('Body template'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Bot token')).dy, telegramTop);

    linked.host.answer!.complete();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(linked.host.reads, greaterThan(reads));
    expect(tester.getTopLeft(find.text('Bot token')).dy, telegramTop);
  });
}
