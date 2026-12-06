// When the link to the host comes back, the operator is told what they
// missed: how long it was down, the frames taken meanwhile and how the run
// moved. A short blip with nothing changed says nothing.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/connection/link_return_notice.dart';
import 'package:skotiq_app/screens/connection/link_status.dart';
import 'package:skotiq_app/screens/night_control/night_control_contracts.dart';
import 'package:skotiq_app/screens/night_control/data/session/session_stats_provider.dart';
import 'package:skotiq_core/models.dart';

import '../../harness/pump_app_screen.dart';

final _l10n = SkotiqLocalizations(const Locale('en'));

void main() {
  group('linkReturnMessage', () {
    test('counts the frames taken while the link was down', () {
      expect(
        linkReturnMessage(
          _l10n,
          away: const Duration(minutes: 2, seconds: 5),
          framesBefore: 10,
          framesAfter: 13,
          before: SequenceExecutionState.running,
          after: SequenceExecutionState.running,
        ),
        'Back in touch with the imaging computer after 2m 5s. '
        '3 frames came in meanwhile.',
      );
    });

    test('says a run that was imaging and ended', () {
      expect(
        linkReturnMessage(
          _l10n,
          away: const Duration(minutes: 5),
          framesBefore: 10,
          framesAfter: 11,
          before: SequenceExecutionState.running,
          after: SequenceExecutionState.completed,
        ),
        'Back in touch with the imaging computer after 5m. '
        '1 frame came in meanwhile. The run finished.',
      );
    });

    test('says no frames came in during a run that kept going', () {
      expect(
        linkReturnMessage(
          _l10n,
          away: const Duration(minutes: 1),
          framesBefore: 4,
          framesAfter: 4,
          before: SequenceExecutionState.running,
          after: SequenceExecutionState.running,
        ),
        endsWith('No frames came in meanwhile.'),
      );
    });

    test('a short blip with nothing changed says nothing', () {
      expect(
        linkReturnMessage(
          _l10n,
          away: const Duration(seconds: 4),
          framesBefore: 4,
          framesAfter: 4,
          before: SequenceExecutionState.idle,
          after: SequenceExecutionState.idle,
        ),
        isNull,
      );
    });
  });

  testWidgets('the notice tells the frames once the link is back', (
    tester,
  ) async {
    final status = StateProvider<RemoteConnectionStatus>(
        (_) => RemoteConnectionStatus.connected);
    final frames = StateProvider<int>((_) => 7);
    final handle = await pumpAppScreen(
      tester,
      const Scaffold(body: LinkReturnNotice()),
      settle: false,
      extraOverrides: <Override>[
        linkStatusProvider.overrideWith((ref) => ref.watch(status)),
        nightSessionStatsProvider.overrideWith(
          (ref) => NightSessionVm(
            metrics: const <MetricVm>[],
            frameCount: ref.watch(frames),
          ),
        ),
      ],
    );
    final container = handle.container;
    container.read(status.notifier).state = RemoteConnectionStatus.reconnecting;
    await tester.pump();
    container.read(frames.notifier).state = 9;
    // A reconnect handshakes again on its way back.
    container.read(status.notifier).state = RemoteConnectionStatus.connecting;
    await tester.pump();
    container.read(status.notifier).state = RemoteConnectionStatus.connected;
    await tester.pump();
    expect(find.textContaining('frames came in'), findsNothing);
    await tester.pump(linkReturnSettle);
    await tester.pump();
    expect(find.textContaining('2 frames came in meanwhile.'), findsOneWidget);
  });
}
