// A phone linked for control only asks the imaging host for full control from
// Settings > Connection, and from any admin-only line: a new code pairing that
// replaces the phone's pairing on the host.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/admin_only.dart';
import 'package:skotiq_app/screens/settings/widgets/connection_settings.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';

import '../../harness/harness.dart';

class _StubAppSettingsNotifier extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

class _Device extends Mock implements RigConnectionDevice {}

class _Session extends Mock implements RigConnectionSession {}

class _Connection extends RigConnectionService {
  _Connection() : super(device: _Device(), session: _Session());

  int pairedAgain = 0;

  @override
  Future<bool> pairAgain() async {
    pairedAgain++;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<_Connection> pumpPhone(
    WidgetTester tester, {
    required bool? adminAccess,
    Widget screen = const ConnectionSettings(),
  }) async {
    final backend = NetworkBackend(
      serverHost: '10.0.0.5',
      serverPort: 8080,
      webSocketPort: 8080,
      autoConnectWebSocket: false,
    );
    addTearDown(backend.dispose);
    final connection = _Connection();
    await pumpAppScreen(
      tester,
      screen,
      extraOverrides: [
        appSettingsProvider.overrideWith(_StubAppSettingsNotifier.new),
        backendProvider.overrideWith(
          (ref) => TestBackendNotifier(ref, backend),
        ),
        networkBackendConnectionStateProvider.overrideWith(
          (ref) => Stream.value(BackendConnectionState.connected),
        ),
        hostUnansweredSecondsProvider.overrideWith(
          (ref) => Stream.value(null),
        ),
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        hostAdminAccessProvider.overrideWith((ref) async => adminAccess),
        rigConnectionProvider.overrideWith((ref) => connection),
      ],
    );
    return connection;
  }

  testWidgets('a control-only link offers full control, which pairs again', (
    tester,
  ) async {
    final connection = await pumpPhone(tester, adminAccess: false);

    final ask = find.byKey(const ValueKey('connection.askFullControl'));
    expect(ask, findsOneWidget);
    await tester.ensureVisible(ask);
    await tester.tap(ask);
    await tester.pump();

    expect(connection.pairedAgain, 1);
  });

  testWidgets('a full-control link is not offered it', (tester) async {
    await pumpPhone(tester, adminAccess: true);
    expect(
      find.byKey(const ValueKey('connection.askFullControl')),
      findsNothing,
    );
  });

  testWidgets('an admin-only line on a phone pairs again when tapped', (
    tester,
  ) async {
    final connection = await pumpPhone(
      tester,
      adminAccess: false,
      screen: const Center(child: AdminOnlyNotice()),
    );

    await tester.tap(find.byKey(const ValueKey('adminOnly.relink')));
    await tester.pump();

    expect(connection.pairedAgain, 1);
  });
}
