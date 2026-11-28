// A phone set to Spanish reads the settings Back button and the imaging host
// link chip in Spanish, as the rest of Settings > Connection does.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/connection/remote_connection_indicator.dart';
import 'package:skotiq_app/screens/settings/settings_screen.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

class _MockNetworkBackend extends Mock implements NetworkBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

Finder _semanticsLabel(Pattern label) => find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.label != null &&
          w.properties.label!.contains(label),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the link chip of a live phone reads in Spanish', (
    tester,
  ) async {
    final backend = _MockNetworkBackend();
    when(() => backend.serverHost).thenReturn('10.0.2.2');
    when(() => backend.serverPort).thenReturn(8080);
    when(() => backend.connectionState)
        .thenReturn(BackendConnectionState.connected);
    when(() => backend.connectionStateStream)
        .thenAnswer((_) => const Stream<BackendConnectionState>.empty());
    when(() => backend.lastLatency).thenReturn(null);
    when(() => backend.latencyStream)
        .thenAnswer((_) => const Stream<Duration>.empty());
    when(() => backend.unansweredPingAge).thenReturn(null);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          locale: const Locale('es'),
          localizationsDelegates: SkotiqLocalizations.localizationsDelegates,
          supportedLocales: SkotiqLocalizations.supportedLocales,
          home: const Scaffold(body: RemoteConnectionIndicator()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      _semanticsLabel(
        'Enlace con el ordenador de captura: En vivo · 10.0.2.2',
      ),
      findsOneWidget,
    );
    expect(find.text('En vivo'), findsOneWidget);
    expect(_semanticsLabel('Imaging host link'), findsNothing);
    expect(find.text('Live'), findsNothing);
  });

  testWidgets('the settings Back button on a phone reads in Spanish', (
    tester,
  ) async {
    await pumpAppScreen(
      tester,
      const SettingsScreen(initialSection: SettingsSectionId.about),
      size: const Size(390, 844),
      locale: const Locale('es'),
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byTooltip('Volver a todos los ajustes'), findsOneWidget);
    expect(find.byTooltip('Back to all settings'), findsNothing);
  });
}
