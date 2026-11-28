// Asking for full control from Settings > Connection pairs again while the
// phone is linked, so the code dialog opens over the app, not over the
// connection screen, which is not on screen then.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_mobile/services/phone_rig_connection.dart';
import 'package:skotiq_remote_protocol/skotiq_remote_protocol.dart';
import 'package:skotiq_mobile/widgets/pairing_code_dialog.dart';

void main() {
  testWidgets('a linked phone asks for the code over the app', (tester) async {
    final appNavigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: appNavigator,
        home: const Scaffold(body: Text('Settings')),
      ),
    );
    final device = PhoneRigConnectionDevice(
      connection: () => throw StateError('pairing reads no connection'),
      savedServers: () => throw StateError('pairing reads no saved rows'),
      appContext: () => appNavigator.currentContext,
    );
    addTearDown(device.dispose);

    final answer = device.askPairingCode(
      DiscoveredServer(name: 'home', host: '10.0.2.2', webPort: 18997),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PairingCodeDialog), findsOneWidget);
    Navigator.of(appNavigator.currentContext!).pop();
    await tester.pumpAndSettle();
    expect(await answer, isA<PairingPromptClosed>());
  });
}
