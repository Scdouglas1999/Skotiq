// A connect started through DeviceConnectionMixin that fails opens the
// connection troubleshooter, and its "Retry connection" connects once more.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/equipment/device_connection_mixin.dart';
import 'package:skotiq_app/widgets/troubleshooter/connection_troubleshooter_dialog.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// A representative ASCOM COM failure: CoCreateInstance returned `0x80040154`
/// (class not registered). The troubleshooter classifies this under
/// [DiagnosticCategory.driver] and shows the friendly driver headline.
const String _ascomClassNotRegistered = '0x80040154 Class not registered';

/// Friendly headline the troubleshooter shows for the driver category. Kept in
/// sync with `_headlineFor(DiagnosticCategory.driver)` in
/// `connection_diagnostic.dart`.
const String _driverHeadline = "The driver isn't responding";

/// A minimal host widget that mixes in [DeviceConnectionMixin] and exposes a
/// single button that drives [connectDevice] with caller-controlled inputs.
class _MixinHost extends ConsumerStatefulWidget {
  const _MixinHost({required this.connectFn});

  static const String deviceId = 'ascom:ASCOM.Simulator.Camera';
  static const String deviceName = 'ASCOM Camera Simulator';

  final Future<void> Function(String) connectFn;

  @override
  ConsumerState<_MixinHost> createState() => _MixinHostState();
}

class _MixinHostState extends ConsumerState<_MixinHost>
    with DeviceConnectionMixin<_MixinHost> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SkotiqButton(
          label: 'Connect',
          onPressed: () => connectDevice(
            deviceId: _MixinHost.deviceId,
            deviceName: _MixinHost.deviceName,
            connectFn: widget.connectFn,
            deviceType: DeviceType.camera,
            driverType: DriverType.ascom,
          ),
        ),
      ),
    );
  }
}

Future<void> _pumpHost(WidgetTester tester, _MixinHost host) async {
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: host,
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('DeviceConnectionMixin.connectDevice troubleshooter routing', () {
    testWidgets(
        'a failed connect shows the troubleshooter dialog and no snackbar',
        (tester) async {
      await _pumpHost(
        tester,
        _MixinHost(
          connectFn: (_) async => throw _ascomClassNotRegistered,
        ),
      );

      await tester.tap(find.widgetWithText(SkotiqButton, 'Connect'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // The troubleshooter dialog is shown with the friendly driver headline.
      expect(find.byType(ConnectionTroubleshooterDialog), findsOneWidget);
      expect(find.textContaining(_driverHeadline, findRichText: true),
          findsOneWidget);
      // The raw driver string is preserved (collapsed behind Technical details).
      expect(find.text('Technical details'), findsOneWidget);
      expect(
        find.text(
          'Failed to connect ASCOM Camera Simulator: $_ascomClassNotRegistered',
        ),
        findsNothing,
      );
    });

    testWidgets('pressing "Retry connection" re-invokes connectFn exactly once',
        (tester) async {
      var connectCalls = 0;
      await _pumpHost(
        tester,
        _MixinHost(
          connectFn: (_) async {
            connectCalls++;
            throw _ascomClassNotRegistered;
          },
        ),
      );

      await tester.tap(find.widgetWithText(SkotiqButton, 'Connect'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // First attempt failed → troubleshooter shown after one connect call.
      expect(find.byType(ConnectionTroubleshooterDialog), findsOneWidget);
      expect(connectCalls, 1);

      // Retry drives exactly one more connect attempt (bounded — single retry,
      // no recursion). The second failure is a snackbar
      // rather than re-opening the dialog.
      await tester.tap(find.widgetWithText(SkotiqButton, 'Retry connection'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(connectCalls, 2);
      // The single-retry contract: no second troubleshooter dialog, and the
      // bare snackbar surfaces the second failure.
      expect(find.byType(ConnectionTroubleshooterDialog), findsNothing);
      expect(
        find.text(
          'Failed to connect ASCOM Camera Simulator: $_ascomClassNotRegistered',
        ),
        findsOneWidget,
      );
    });
  });
}
