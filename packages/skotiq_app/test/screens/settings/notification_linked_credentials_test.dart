import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/admin_only.dart';
import 'package:skotiq_app/screens/settings/widgets/notification_settings.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

import '../../harness/pump_app_screen.dart';

/// A linked client, driven through a [NetworkBackend] stand-in.
class _MockNetworkBackend extends Mock implements NetworkBackend {}

_MockNetworkBackend _networkBackend() {
  final backend = _MockNetworkBackend();
  final events = StreamController<SkotiqEvent>.broadcast();
  final polar = StreamController<Map<String, dynamic>>.broadcast();
  when(() => backend.eventStream).thenAnswer((_) => events.stream);
  when(() => backend.polarAlignmentEvents).thenAnswer((_) => polar.stream);
  when(() => backend.dispatchPluginNodesLocally).thenReturn(false);
  when(() => backend.dispose()).thenAnswer((_) {
    events.close();
    polar.close();
  });
  return backend;
}

class _SwappableBackendNotifier extends BackendNotifier {
  _SwappableBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }

  void switchTo(SkotiqBackend backend) => state = backend;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a link without admin access is told the credentials are the host '
    "admin's, and is offered no second Discord or Pushover form",
    (tester) async {
      final host = _networkBackend();
      addTearDown(host.dispose);

      await pumpAppScreen(
        tester,
        const NotificationSettings(),
        size: const Size(1200, 1600),
        settle: false,
        extraOverrides: [
          backendProvider.overrideWith(
            (ref) => _SwappableBackendNotifier(ref, host),
          ),
          appSettingsProvider.overrideWith(_HiddenCredentials.new),
          hostAdminAccessProvider.overrideWith((ref) async => false),
        ],
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.text('Email, webhook, Telegram, Discord and Pushover'),
        findsOneWidget,
      );
      expect(find.byType(AdminOnlyNotice), findsWidgets);
      expect(find.text('Webhook URL'), findsNothing);
      expect(find.text('API token'), findsNothing);
      expect(find.textContaining(credentialSetMarker), findsNothing);
      expect(find.text('Test Discord'), findsNothing);
      expect(find.text('Test Pushover'), findsNothing);
    },
  );
}

class _HiddenCredentials extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState(
        discordWebhook: credentialSetMarker,
        pushoverKey: credentialSetMarker,
      );
}
