// Settings > Connection on a phone set to Spanish reads in Spanish: the
// status row, the server rows, Discovery and the capability list.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/widgets/connection_settings.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

import '../../harness/harness.dart';

class _StubAppSettingsNotifier extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a linked phone in Spanish shows the page in Spanish', (
    tester,
  ) async {
    final backend = NetworkBackend(
      serverHost: '10.0.0.5',
      serverPort: 8080,
      webSocketPort: 8080,
      autoConnectWebSocket: false,
    );
    addTearDown(backend.dispose);

    await pumpAppScreen(
      tester,
      const ConnectionSettings(),
      locale: const Locale('es'),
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
      ],
    );

    for (final spanish in [
      'ESTADO DEL SERVIDOR',
      'Estado de la conexión',
      'Conectado',
      'Dirección del servidor',
      'DESCUBRIMIENTO',
      'Buscar cámaras QHY',
      'FUNCIONES REMOTAS',
    ]) {
      expect(find.text(spanish), findsWidgets, reason: spanish);
    }
    for (final english in [
      'SERVER STATUS',
      'Connection status',
      'Connected',
      'Server address',
      'DISCOVERY',
      'Look for QHY cameras',
      'REMOTE FEATURES',
      'Disconnect',
    ]) {
      expect(find.text(english), findsNothing, reason: english);
    }
  });
}
