import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../localization/skotiq_localizations.dart';
import '../../../services/run_control/run_control.dart';
import '../../../services/sequence_action_service.dart';
import '../../../tours/tour_target.dart';
import '../../../widgets/run_status/run_transport_button.dart';
import '../../../utils/snackbar_helper.dart';
import '../../night_control/skip_step_guard.dart';

/// Pause or resume, stop and skip for a phone's Sequencer, as compact
/// buttons that sit in the plan row while a run is live.
class MobilePlaybackBar extends ConsumerWidget {
  final SkotiqColors colors;

  /// This bar is the tour's run-controls target; only one bar on a screen
  /// may be.
  final bool tourTarget;

  const MobilePlaybackBar({
    super.key,
    required this.colors,
    this.tourTarget = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final transport = ref.watch(sequencerRunTransportProvider);
    Future<void> stopSequence() async {
      final result = await ref.read(sequenceActionServiceProvider).stop();
      if (!context.mounted) return;
      context.showCommandActionResult(result);
    }

    final pauseResume = transport.pauseResume?.enabled == true;
    final canPause = pauseResume && !transport.resumes;
    final canStop = transport.stop?.enabled == true;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Play / Pause / Resume — the primary transport button.
        RunTransportButton(
          key: tourTarget ? TourTarget.sequencerTransport.key : null,
          icon: transport.resumes ? LucideIcons.play : LucideIcons.pause,
          label:
              l10n.text(transport.resumes ? 'nightCtlResume' : 'nightCtlPause'),
          active: canPause,
          enabled: pauseResume,
          onPressed: () async {
            final service = ref.read(sequenceActionServiceProvider);
            final result =
                await (transport.resumes ? service.resume() : service.pause());
            if (!context.mounted) return;
            context.showCommandActionResult(result);
          },
        ),

        const SizedBox(width: SkotiqTokens.spaceXs),

        // Stop button — hold-to-confirm so a thumb-slip during an
        // overnight session can't abort the run. Enabled wherever a stop
        // is meaningful, including a retry from stopFailed / cleanupFailed.
        HoldToStop(
          enabled: canStop,
          holdColor: colors.error,
          confirmText: l10n.text('nightCtlStopHold'),
          semanticsLabel: l10n.text('runBarStopSemantics'),
          onConfirmed: stopSequence,
          faceSemantics: true,
          face: (onPressed) => RunTransportButton(
            icon: LucideIcons.square,
            label: l10n.text('nightCtlStop'),
            enabled: canStop,
            onPressed: onPressed ?? stopSequence,
          ),
        ),

        const SizedBox(width: SkotiqTokens.spaceXs),

        RunTransportButton(
          icon: LucideIcons.skipForward,
          label: l10n.text('runBarSkip'),
          enabled: transport.skip?.enabled == true,
          onPressed: () async {
            if (!await confirmSkipStep(context, ref)) return;
            if (!context.mounted) return;
            final result = await ref.read(sequenceActionServiceProvider).skip();
            if (!context.mounted) return;
            context.showCommandActionResult(result);
          },
        ),
      ],
    );
  }
}
