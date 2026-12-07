// Linked to nothing, the connection sheet still leads somewhere: to the way
// of linking a computer, as Tonight's Not linked card does. A link the host
// refuses can still be let go of.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/connection/remote_connection_indicator.dart';
import 'package:skotiq_app/screens/connection/rig_connect_entry.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart' show BackendConnectionState;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../../skotiq_core/test/harness/linked_host.dart';

class _Disconnected extends BackendNotifier {
  _Disconnected(super.ref) {
    state = DisconnectedBackend();
  }
}

void main() {
  testWidgets('with no host the sheet offers the link', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          launchRoleProvider.overrideWithValue(LaunchRole.mobile),
          backendProvider.overrideWith(_Disconnected.new),
          openRigConnectProvider.overrideWith((ref) => (_) => opened++),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showRemoteConnectionSheet(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    expect(DisconnectedBackend().hostPlace, HostPlace.none);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final link = find.byKey(const ValueKey('connectionSheet.linkRig'));
    expect(link, findsOneWidget);
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(opened, 1);
  });

  for (final state in <BackendConnectionState>[
    BackendConnectionState.error,
    BackendConnectionState.reconnecting,
  ]) {
    testWidgets('a ${state.name} link still offers Disconnect on a phone',
        (tester) async {
      final host = MockLinkedBackend();
      when(() => host.connectionState).thenReturn(state);
      when(() => host.connectionStateStream)
          .thenAnswer((_) => const Stream<BackendConnectionState>.empty());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            launchRoleProvider.overrideWithValue(LaunchRole.mobile),
            linkedHostLinkProvider.overrideWith((ref) => host),
          ],
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showRemoteConnectionSheet(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Disconnect to link another computer'), findsOneWidget);
    });
  }
}
