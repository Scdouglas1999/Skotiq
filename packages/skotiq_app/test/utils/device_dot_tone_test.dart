import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/utils/device_type_ui.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

Future<InstrumentTone> _toneOf(
  WidgetTester tester,
  DeviceConnectionState state, {
  StaleReadings? stale,
}) async {
  late InstrumentTone tone;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [staleReadingsProvider.overrideWith((ref, key) => stale)],
      child: Consumer(
        builder: (context, ref, _) {
          tone = deviceDotTone(ref, DeviceType.mount, state, 'ascom:NYX');
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return tone;
}

void main() {
  testWidgets('a connected device with current readings is green', (
    tester,
  ) async {
    expect(
      await _toneOf(tester, DeviceConnectionState.connected),
      InstrumentTone.success,
    );
  });

  testWidgets('a connected device whose heartbeat is degraded is amber', (
    tester,
  ) async {
    expect(
      await _toneOf(
        tester,
        DeviceConnectionState.connected,
        stale: const StaleReadings(reason: 'reconnecting'),
      ),
      InstrumentTone.warning,
    );
  });

  testWidgets('a disconnected device is idle', (tester) async {
    expect(
      await _toneOf(tester, DeviceConnectionState.disconnected),
      InstrumentTone.idle,
    );
  });
}
