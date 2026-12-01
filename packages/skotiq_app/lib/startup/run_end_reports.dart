import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';

import '../screens/sequencer/widgets/notes_panel.dart';
import '../screens/sequencer/widgets/session_report_dialog.dart';
import 'app_ui_context.dart';

/// The title the post-run journal prompt starts with: the time on the
/// operator's clock, to the minute.
String runNoteTitle(Clock clock) => 'Run on ${clock.dateHm(clock.nowUtc())}';

/// Which run ends this window reports: those of runs it saw under way, each
/// run once.
///
/// A linked client is handed the host's last run end when it connects; a run
/// that had ended before this window saw it running is not news.
class RunEndWatch {
  bool _sawRunUnderWay = false;
  final Set<(int?, int)> _reported = {};

  /// This window's run moved to [state].
  void runIs(SequenceExecutionState state) {
    if (state.isBusy) _sawRunUnderWay = true;
  }

  /// The host serving this window changed: a run seen under way on the old
  /// one says nothing about the new one's last run end, and the new one's
  /// run and session ids are its own.
  void hostChanged() {
    _sawRunUnderWay = false;
    _reported.clear();
  }

  /// Whether [result] is a run end to report now. Marks it reported.
  bool takes(SequenceTerminalRunResult result) {
    final sessionId = result.dbSessionId;
    if (sessionId == null || !_sawRunUnderWay) return false;
    _sawRunUnderWay = false;
    return _reported.add((result.runId, sessionId));
  }
}

/// Reports a run's end on whatever screen is open: the Session Report, then
/// the journal prompt, or, for a run nobody is watching, a report queued in
/// Analytics > History.
class RunEndReports extends ConsumerStatefulWidget {
  const RunEndReports({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<RunEndReports> createState() => _RunEndReportsState();
}

class _RunEndReportsState extends ConsumerState<RunEndReports> {
  final _watch = RunEndWatch();

  @override
  void initState() {
    super.initState();
    _watch.runIs(ref.read(sequenceExecutionStateProvider));
    ref.listenManual<SequenceExecutionState>(
      sequenceExecutionStateProvider,
      (_, next) => _watch.runIs(next),
    );
    ref.listenManual(backendProvider, (previous, next) {
      if (!identical(previous, next)) _watch.hostChanged();
    });
    ref.listenManual<SequenceTerminalRunResult?>(
      sequenceTerminalRunResultProvider,
      (previous, next) {
        if (!mounted || next == null) return;
        if (previous?.generation == next.generation) return;
        if (!_watch.takes(next)) return;
        final sessionId = next.dbSessionId!;
        final runId = next.runId;
        // After the frame: the executor finishes its state update before a
        // route is pushed over it.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _report(sessionId, runId);
        });
      },
    );
  }

  void _report(int sessionId, int? runId) {
    // While the autopilot holds the rig the next run end is minutes away; a
    // modal per run would stack over whatever screen the operator is on.
    if (ref.read(sessionReportPresentationProvider) ==
        SessionReportPresentation.queued) {
      ref.read(pendingSessionReportsProvider.notifier).enqueue(
            PendingSessionReport(
              sessionId: sessionId,
              runId: runId,
              endedAt: ref.read(clockProvider).instant,
            ),
          );
      final waiting = ref.read(pendingSessionReportsProvider).length;
      ref.read(uiNotificationProvider.notifier).showInfo(
            waiting == 1
                ? 'Unattended run finished. Its report is waiting in '
                    'Analytics > History.'
                : '$waiting unattended runs finished. Their reports are '
                    'waiting in Analytics > History.',
            title: 'Session report ready',
          );
      return;
    }
    final ui = appUiContext(ref.read, context);
    if (ui == null || !ui.mounted) return;
    SessionReportDialog.show(ui, sessionId, runId: runId);
    _promptForNote(runId);
  }

  /// The journal prompt for the run that just ended, above its report, when
  /// the setting allows it and the plan names a target to attach it to. The
  /// note is prefilled with the run's time and counts.
  Future<void> _promptForNote(int? runId) async {
    bool enabled;
    try {
      enabled = await ref.read(promptForNotesAfterRunProvider.future);
    } catch (e) {
      Log.warning(
        'The journal prompt setting could not be read; asking anyway: $e',
        source: 'RunEndReports',
      );
      enabled = true;
    }
    if (!enabled || !mounted) return;
    final sequence = ref.read(currentSequenceProvider);
    if (sequence == null) return;
    final primaryTarget =
        sequence.nodes.values.whereType<TargetHeaderNode>().firstOrNull;
    if (primaryTarget == null) return;
    final liveStats = ref.read(liveSequenceStatsProvider);
    final body = liveStats == null
        ? '_How did this run go?_'
        : buildAutoPromptNoteBody(
            sequenceName: sequence.name,
            wallClock: Duration(
              milliseconds: (liveStats.wallClockSecs * 1000).round(),
            ),
            framesCaptured: liveStats.framesCaptured,
            framesRejected: liveStats.framesRejected,
            triggerFires: liveStats.triggerFires,
            autofocusRuns: liveStats.autofocusRuns,
            meridianFlips: liveStats.meridianFlips,
          );
    final ui = appUiContext(ref.read, context);
    if (ui == null || !ui.mounted) return;
    await showDialog<void>(
      context: ui,
      builder: (_) => NotesQuickPromptDialog(
        targetId: primaryTarget.targetName,
        sequenceRunId: runId,
        prefilledBody: body,
        prefilledTitle: runNoteTitle(ref.read(clockProvider)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
