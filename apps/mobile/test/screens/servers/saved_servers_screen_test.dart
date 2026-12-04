// Widget tests for SavedServersScreen: the rows, the row menu (rename,
// notes, remove), the add action, and the row tap handing the row to the
// connect flow.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_remote_protocol/client.dart';
import 'package:skotiq_mobile/screens/servers/saved_servers_screen.dart';
import 'package:skotiq_mobile/services/saved_servers_service.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Device extends Mock implements RigConnectionDevice {}

class _Session extends Mock implements RigConnectionSession {}

/// The connect flow, recording the rows handed to it.
class _Connection extends RigConnectionService {
  _Connection() : super(device: _Device(), session: _Session());

  final handed = <String>[];

  @override
  Future<bool> connect(
    DiscoveredServer server, {
    String? savedServerId,
    SavedPairing? savedPairing,
  }) async {
    handed.add('${server.host}:${server.webPort} $savedServerId');
    return false;
  }
}

Future<void> _pump(
  WidgetTester tester, {
  required SavedServersService service,
  Future<SavedServer?> Function(BuildContext)? onAddServer,
  _Connection? connection,
  void Function()? onSelected,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        savedServersServiceProvider.overrideWithValue(service),
        if (connection != null)
          rigConnectionProvider.overrideWith((ref) => connection),
      ],
      child: MaterialApp(
        theme: ThemeData(extensions: const [SkotiqColors.dark]),
        home: SavedServersScreen(
          onAddServer: onAddServer,
          onServerSelected: (_, __) => onSelected?.call(),
        ),
      ),
    ),
  );
  // Two pumps: one for the FutureProvider to resolve, one for the
  // ListView to lay out.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      // Skip the legacy migration so the test starts with a clean list.
      SavedServersStorageKeys.migrated: true,
    });
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
  });

  testWidgets('renders three saved-server rows with display name + host', (
    tester,
  ) async {
    final service = SavedServersService();
    await service.add(
      displayName: 'Observatory',
      host: '10.0.0.10',
      port: 8080,
      lastConnectedAt: DateTime.now().subtract(const Duration(minutes: 30)),
    );
    await service.add(
      displayName: 'Backyard',
      host: '10.0.0.20',
      port: 8080,
      lastConnectedAt: DateTime.now().subtract(const Duration(hours: 6)),
    );
    await service.add(
      displayName: 'Travel scope',
      host: '192.168.4.55',
      port: 8443,
      lastConnectedAt: DateTime.now().subtract(const Duration(days: 3)),
    );

    await _pump(tester, service: service);

    expect(find.text('Observatory'), findsOneWidget);
    expect(find.text('Backyard'), findsOneWidget);
    expect(find.text('Travel scope'), findsOneWidget);
    expect(find.textContaining('10.0.0.10:8080'), findsOneWidget);
    expect(find.textContaining('10.0.0.20:8080'), findsOneWidget);
    expect(find.textContaining('192.168.4.55:8443'), findsOneWidget);
    // Recency ordering: Observatory (most recent) should appear above
    // Backyard which should appear above Travel scope.
    final observatoryY = tester.getTopLeft(find.text('Observatory')).dy;
    final backyardY = tester.getTopLeft(find.text('Backyard')).dy;
    final travelY = tester.getTopLeft(find.text('Travel scope')).dy;
    expect(observatoryY, lessThan(backyardY));
    expect(backyardY, lessThan(travelY));
  });

  testWidgets('empty state surfaces when no servers are saved', (tester) async {
    final service = SavedServersService();
    await _pump(tester, service: service);
    expect(find.text('No saved servers yet'), findsOneWidget);
  });

  testWidgets('a row whose host refuses its token goes to the connect flow, '
      'which offers pairing again, and the list closes onto it', (
    tester,
  ) async {
    // A live host that refuses the saved token.
    final host = (await tester.runAsync(
      () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    ))!;
    addTearDown(() => host.close(force: true));
    host.listen((request) async {
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
    });
    final service = SavedServersService();
    final row = (await tester.runAsync(
      () => service.add(
        displayName: 'Backyard',
        host: '127.0.0.1',
        port: host.port,
        authToken: 'revoked-token',
      ),
    ))!;
    final connection = _Connection();
    var selected = 0;
    await _pump(
      tester,
      service: service,
      connection: connection,
      onSelected: () => selected++,
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(find.text('Backyard'), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.text('Backyard'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();

    expect(connection.handed, ['127.0.0.1:${host.port} ${row.id}']);
    expect(selected, 1);
  });

  testWidgets('long-press surfaces rename / notes / remove menu', (
    tester,
  ) async {
    final service = SavedServersService();
    await service.add(
      displayName: 'Observatory',
      host: '10.0.0.10',
      port: 8080,
    );
    await _pump(tester, service: service);

    await tester.longPress(find.text('Observatory'));
    await tester.pumpAndSettle();

    expect(find.text('Rename'), findsOneWidget);
    expect(find.text('Edit notes'), findsOneWidget);
    expect(find.text('Remove'), findsOneWidget);
  });

  testWidgets('remove action through the menu wipes the row', (tester) async {
    final service = SavedServersService();
    final row = await service.add(
      displayName: 'Backyard',
      host: '10.0.0.20',
      port: 8080,
      authToken: 'paired-token',
    );
    expect(await service.tokenFor(row.id), 'paired-token');

    await _pump(tester, service: service);
    expect(find.text('Backyard'), findsOneWidget);

    await tester.longPress(find.text('Backyard'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    // Confirmation dialog: tap the Remove button.
    expect(find.text('Remove Backyard?'), findsOneWidget);
    await tester.tap(find.widgetWithText(SkotiqButton, 'Remove'));
    await tester.pumpAndSettle();

    expect(find.text('Backyard'), findsNothing);
    expect(await service.loadAll(), isEmpty);
    expect(
      await service.tokenFor(row.id),
      isNull,
      reason: 'remove must wipe the secure-storage token',
    );
  });

  testWidgets('rename action persists the new display name', (tester) async {
    final service = SavedServersService();
    await service.add(displayName: 'Old name', host: '10.0.0.30', port: 8080);
    await _pump(tester, service: service);

    await tester.longPress(find.text('Old name'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Permanent pier');
    await tester.tap(find.widgetWithText(SkotiqButton, 'Save'));
    await tester.pumpAndSettle();

    expect(find.text('Permanent pier'), findsOneWidget);
    expect(find.text('Old name'), findsNothing);
    final reloaded = (await service.loadAll()).single;
    expect(reloaded.displayName, 'Permanent pier');
  });

  testWidgets('rename persistence failure stays visible and is retryable', (
    tester,
  ) async {
    final service = _FailingRenameService();
    await service.add(displayName: 'Old name', host: '10.0.0.30', port: 8080);
    await _pump(tester, service: service);

    await tester.longPress(find.text('Old name'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Lost edit');
    await tester.tap(find.widgetWithText(SkotiqButton, 'Save'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not update Old name'), findsOneWidget);
    expect(find.text('Old name'), findsOneWidget);
    expect((await service.loadAll()).single.displayName, 'Old name');

    // The failed operation must release the screen-wide busy gate.
    await tester.longPress(find.text('Old name'));
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsOneWidget);
  });

  testWidgets(
    'FAB invokes the onAddServer callback and refreshes when it returns a row',
    (tester) async {
      final service = SavedServersService();
      var calls = 0;
      await _pump(
        tester,
        service: service,
        onAddServer: (_) async {
          calls++;
          return service.add(
            displayName: 'Added via FAB',
            host: '10.0.0.99',
            port: 8080,
          );
        },
      );

      expect(find.text('No saved servers yet'), findsOneWidget);
      await tester.tap(find.text('Add server'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('Added via FAB'), findsOneWidget);
    },
  );

  testWidgets('add-server failure is visible and leaves the action retryable', (
    tester,
  ) async {
    final service = SavedServersService();
    var calls = 0;
    await _pump(
      tester,
      service: service,
      onAddServer: (_) async {
        calls++;
        throw StateError('pairing service unavailable');
      },
    );

    await tester.tap(find.text('Add server'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not add server'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Add server'));
    await tester.pumpAndSettle();
    expect(calls, 2, reason: 'the failed callback must release the busy gate');
  });

  testWidgets('notes line shows under the row when set', (tester) async {
    final service = SavedServersService();
    await service.add(
      displayName: 'Observatory',
      host: '10.0.0.10',
      port: 8080,
      notes: 'Permanent pier · 5 m USB run',
    );
    await _pump(tester, service: service);
    expect(find.text('Permanent pier · 5 m USB run'), findsOneWidget);
  });

  group('relay servers', () {
    test(
      'upsertRelay round-trips through persistence + secure storage',
      () async {
        final service = SavedServersService();
        final added = await service.upsertRelay(
          displayName: 'Remote rig',
          relayUrl: 'wss://relay.example.com',
          relayApplianceId: 'abcd-wxyz-2345',
          relayAllowInsecureTls: true,
          authToken: 'appliance-bearer',
          lastConnectedAt: DateTime.now(),
        );
        expect(added.isRelay, isTrue);
        expect(await service.tokenFor(added.id), 'appliance-bearer');

        // Reload from disk (fresh service instance over the same mock prefs +
        // secure storage) to prove the non-secret fields survive serialization
        // and the token stays in secure storage, not the JSON blob.
        final reloaded = (await SavedServersService().loadAll()).single;
        expect(reloaded.id, added.id);
        expect(reloaded.displayName, 'Remote rig');
        expect(reloaded.relayUrl, 'wss://relay.example.com');
        expect(reloaded.relayApplianceId, 'abcd-wxyz-2345');
        expect(reloaded.relayAllowInsecureTls, isTrue);
        expect(reloaded.isRelay, isTrue);
        // The token lives only in secure storage — the round-tripped row must
        // not carry it in the JSON-backed model.
        expect(reloaded.authToken, isNull);
        expect(await service.tokenFor(reloaded.id), 'appliance-bearer');
      },
    );

    test(
      'upsertRelay updates the existing row instead of duplicating',
      () async {
        final service = SavedServersService();
        final first = await service.upsertRelay(
          displayName: 'Remote rig',
          relayUrl: 'wss://relay.example.com',
          relayApplianceId: 'abcd-wxyz-2345',
        );
        final second = await service.upsertRelay(
          displayName: 'Remote rig',
          relayUrl: 'wss://relay.example.com',
          relayApplianceId: 'abcd-wxyz-2345',
          authToken: 'new-bearer',
          lastConnectedAt: DateTime.now(),
        );
        expect(second.id, first.id, reason: 'matched on relay url + appliance');
        expect((await service.loadAll()).length, 1);
        expect(await service.tokenFor(first.id), 'new-bearer');
      },
    );

    testWidgets('relay row renders a RELAY badge + relay endpoint line', (
      tester,
    ) async {
      final service = SavedServersService();
      await service.upsertRelay(
        displayName: 'Remote rig',
        relayUrl: 'wss://relay.example.com',
        relayApplianceId: 'abcd-wxyz-2345',
        lastConnectedAt: DateTime.now().subtract(const Duration(minutes: 5)),
      );
      await _pump(tester, service: service);

      expect(find.text('Remote rig'), findsOneWidget);
      // Distinct visual marker for relay entries.
      expect(find.text('RELAY'), findsOneWidget);
      // Secondary line shows the relay endpoint + appliance id rather than
      // the synthetic loopback host:port.
      expect(
        find.textContaining('wss://relay.example.com · abcd-wxyz-2345'),
        findsOneWidget,
      );
      expect(find.textContaining('127.0.0.1'), findsNothing);
    });

    test('a v1 (pre-relay) blob still loads as a direct entry', () async {
      // Simulate a saved-servers list written by a build that predates the
      // relay fields: no relayUrl/relayApplianceId keys at all.
      SharedPreferences.setMockInitialValues(<String, Object>{
        SavedServersStorageKeys.migrated: true,
        SavedServersStorageKeys.list:
            '[{"id":"legacy1",'
            '"displayName":"Old rig","host":"10.0.0.5","port":8080}]',
      });
      final service = SavedServersService();
      final rows = await service.loadAll();
      expect(rows, hasLength(1));
      expect(rows.single.isRelay, isFalse);
      expect(rows.single.host, '10.0.0.5');
    });
  });
}

class _FailingRenameService extends SavedServersService {
  @override
  Future<SavedServer> rename(String id, String displayName) {
    throw StateError('disk full');
  }
}
