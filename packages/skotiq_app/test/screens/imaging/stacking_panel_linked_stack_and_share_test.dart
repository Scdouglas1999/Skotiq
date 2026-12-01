// Stack & Share on a linked client: the host's sessions are offered, and the
// launcher shows what the host would stack in them.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/stacking_panel.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_remote_protocol/wire_models.dart'
    show StackSelectionCounts;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;

/// The host's Stack & Share as a linked client reaches it.
class _HostRunner implements StackAndShareRunner {
  final asked = <int>[];

  @override
  Future<StackSelectionCounts> selection({
    required int sessionId,
    required StackAndShareConfig config,
  }) async {
    asked.add(sessionId);
    return const StackSelectionCounts(
      targetName: 'Host target M 81',
      perFilterCounts: {'L': 12},
      totalIntegrationSecs: 1440,
      selectedCount: 12,
      excludedCount: 0,
    );
  }

  @override
  Future<StackAndShareRun> run({
    required int sessionId,
    required StackAndShareConfig config,
    void Function(StackAndShareProgress progress)? onProgress,
    StackAndShareCancel? cancel,
  }) =>
      throw StateError('the run is not under test');
}

ImagingSession _session(int id, String name, DateTime start, int frames) =>
    ImagingSession(
      id: id,
      name: name,
      startTime: start,
      totalExposures: frames,
      successfulExposures: frames,
      failedExposures: 0,
      totalIntegrationSecs: frames * 60.0,
      autofocusCount: 0,
      status: 'completed',
    );

void main() {
  testWidgets('a linked client stacks one of the host sessions on the host',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 1400);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    final runner = _HostRunner();
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        launchRoleProvider.overrideWithValue(LaunchRole.linkedClient),
        connectedCameraIdProvider.overrideWithValue(null),
        stackAndShareRunnerProvider.overrideWithValue(runner),
        allSessionsProvider.overrideWith(
          (ref) => Stream.value([
            _session(7, 'Host night', DateTime(2026, 11, 30, 21, 40), 12),
            _session(6, 'Host M 51', DateTime(2026, 11, 29, 22, 5), 30),
          ]),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: StackingPanel(colors: SkotiqColors.dark)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('Host night'), findsOneWidget);
    final button = tester.widget<SkotiqButton>(
      find.widgetWithText(SkotiqButton, 'Stack & Share on imaging host'),
    );
    expect(button.onPressed, isNotNull);

    await tester.tap(
      find.widgetWithText(SkotiqButton, 'Stack & Share on imaging host'),
    );
    await tester.pumpAndSettle();

    expect(runner.asked, [7]);
    expect(find.text('Host target M 81'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  });
}
