// A weather card states wind in km/h: the driver reports m/s, so the card
// converts before it labels the number.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/equipment/widgets/connected_device_card.dart';
import 'package:skotiq_app/screens/equipment/widgets/device_tile_width.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;

void main() {
  testWidgets('a 10 m/s wind reads 36.0 km/h', (tester) async {
    final container = ProviderContainer(
      overrides: [inMemoryDatabaseOverride()],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          localizationsDelegates: SkotiqLocalizations.localizationsDelegates,
          supportedLocales: SkotiqLocalizations.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(
              child: DeviceTileWidth(
                width: 520,
                child: ConnectedDeviceCard(type: DeviceType.weather),
              ),
            ),
          ),
        ),
      ),
    );
    final notifier = container.read(weatherStateProvider.notifier);
    notifier.setConnecting('sim:weather:0', 'Weather sim');
    notifier.setConnected();
    notifier.updateConditions(windSpeed: 10);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show details'));
    await tester.pumpAndSettle();

    expect(find.text('36.0 km/h'), findsOneWidget);
    expect(find.text('10.0 km/h'), findsNothing);
  });
}
