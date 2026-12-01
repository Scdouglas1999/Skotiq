// Settings › Logs: the source filter is a plain select beside the level
// chips, the select's own field with no bordered box around it.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/log_viewer.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/select_frame.dart';

class _MockLoggingService extends Mock implements LoggingService {}

void main() {
  testWidgets('the source filter is one field', (tester) async {
    final logging = _MockLoggingService();
    when(logging.getRecentLogs).thenReturn([
      LogEntry(
        timestamp: DateTime.utc(2026, 8, 3, 21),
        level: LogLevel.info,
        message: 'camera connected',
        source: 'Camera',
      ),
      LogEntry(
        timestamp: DateTime.utc(2026, 8, 3, 21, 1),
        level: LogLevel.warning,
        message: 'guide star faint',
        source: 'Guider',
      ),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [loggingServiceProvider.overrideWithValue(logging)],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: SettingsFormScope(narrow: false, child: LogViewer()),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final select = find.byType(SkotiqDropdown);
    expect(find.descendant(of: select, matching: find.text('All sources')),
        findsOneWidget);
    expectSelectHasOneFrame(tester, select);
  });
}
