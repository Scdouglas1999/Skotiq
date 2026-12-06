// Settings › Logs on a small phone: the page scrolls as one when the pane is
// too short for the bars and a filling list, and an entry with a long source
// tag wraps instead of overflowing.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/log_viewer.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

class _MockLoggingService extends Mock implements LoggingService {}

void main() {
  testWidgets('a short narrow pane scrolls and long entries fit',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 380);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final logging = _MockLoggingService();
    when(logging.getRecentLogs).thenReturn([
      for (var i = 0; i < 20; i++)
        LogEntry(
          timestamp: DateTime.utc(2026, 8, 3, 21, i),
          level: LogLevel.info,
          message: 'GET /api/logs/recent answered in 12 ms',
          source: 'RemoteSequencerHandlers',
        ),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [loggingServiceProvider.overrideWithValue(logging)],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: SettingsFormScope(narrow: true, child: LogViewer()),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(SingleChildScrollView), findsWidgets);
  });
}
