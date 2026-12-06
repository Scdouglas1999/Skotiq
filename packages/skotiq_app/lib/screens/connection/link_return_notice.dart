import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../localization/skotiq_localizations.dart';
import '../../utils/snackbar_helper.dart';
import '../night_control/data/session/session_stats_provider.dart';
import 'link_status.dart';

/// How long the mirror is given to catch up with the host after the link
/// comes back, before what changed is read.
const Duration linkReturnSettle = Duration(seconds: 3);

/// A dropout shorter than this, with nothing changed, is not worth a word.
const Duration linkReturnQuietUnder = Duration(seconds: 10);

/// What the link knew when it went down.
typedef LinkDropSnapshot = ({
  DateTime at,
  int? frames,
  SequenceExecutionState lifecycle,
});

bool _down(RemoteConnectionStatus status) => switch (status) {
      RemoteConnectionStatus.notAnswering ||
      RemoteConnectionStatus.reconnecting ||
      RemoteConnectionStatus.serverOffline ||
      RemoteConnectionStatus.error =>
        true,
      _ => false,
    };

bool _imaging(SequenceExecutionState state) =>
    state == SequenceExecutionState.running ||
    state == SequenceExecutionState.recovering;

/// What happened while the link was down, or null when nothing is worth
/// telling (a short blip with no frames and the run where it was).
String? linkReturnMessage(
  SkotiqLocalizations l10n, {
  required Duration away,
  required int? framesBefore,
  required int? framesAfter,
  required SequenceExecutionState before,
  required SequenceExecutionState after,
}) {
  final taken = framesBefore != null && framesAfter != null
      ? framesAfter - framesBefore
      : null;
  final runChanged = before != after && _imaging(before);
  final gained = taken != null && taken > 0;
  if (away < linkReturnQuietUnder && !gained && !runChanged) {
    return null;
  }
  final parts = <String>[
    l10n.text(
      'linkBack',
      params: <String, String>{
        'away': DurationFormat.of(away, style: DurationStyle.short),
      },
    ),
    if (gained)
      l10n.text(
        taken == 1 ? 'linkBackFrame1' : 'linkBackFrames',
        params: <String, String>{'count': '$taken'},
      )
    else if (_imaging(before) && _imaging(after))
      l10n.text('linkBackNoFrames'),
    if (runChanged)
      l10n.text(switch (after) {
        SequenceExecutionState.completed => 'linkBackRunFinished',
        SequenceExecutionState.failed => 'linkBackRunFailed',
        SequenceExecutionState.paused => 'linkBackRunPaused',
        _ => 'linkBackRunStopped',
      }),
  ];
  return parts.join(' ');
}

/// Tells the operator, once the link to the host is back, what they missed:
/// how long it was down, the frames taken meanwhile and how the run moved.
/// Draws nothing.
class LinkReturnNotice extends ConsumerStatefulWidget {
  const LinkReturnNotice({super.key});

  @override
  ConsumerState<LinkReturnNotice> createState() => _LinkReturnNoticeState();
}

class _LinkReturnNoticeState extends ConsumerState<LinkReturnNotice> {
  LinkDropSnapshot? _drop;
  Timer? _settle;

  @override
  void dispose() {
    _settle?.cancel();
    super.dispose();
  }

  SequenceExecutionState _lifecycle() =>
      ref.read(runRecordProvider.select((r) => r.lifecycle));

  int? _frames() => ref.read(nightSessionStatsProvider).frameCount;

  void _onStatus(
      RemoteConnectionStatus? previous, RemoteConnectionStatus next) {
    if (_down(next)) {
      _settle?.cancel();
      // The first moment it went down counts, not each change while down.
      if (previous == RemoteConnectionStatus.connected && _drop == null) {
        // The link was quiet from the host's last answer, before the phone
        // noticed.
        final quiet = ref.read(hostUnansweredSecondsProvider).valueOrNull;
        final now = ref.read(clockProvider).now();
        _drop = (
          at: quiet == null ? now : now.subtract(Duration(seconds: quiet)),
          frames: _frames(),
          lifecycle: _lifecycle(),
        );
      }
      return;
    }
    // A reconnect handshakes again on its way back: still the same dropout.
    if (next == RemoteConnectionStatus.connecting) {
      _settle?.cancel();
      return;
    }
    if (next != RemoteConnectionStatus.connected) {
      // Unlinked, or the demo rig: nothing to report back about.
      _settle?.cancel();
      _drop = null;
      return;
    }
    final drop = _drop;
    if (drop == null) return;
    _settle?.cancel();
    final backAt = ref.read(clockProvider).now();
    _settle = Timer(linkReturnSettle, () {
      if (!mounted) return;
      _drop = null;
      final message = linkReturnMessage(
        SkotiqLocalizations.of(context),
        away: backAt.difference(drop.at),
        framesBefore: drop.frames,
        framesAfter: _frames(),
        before: drop.lifecycle,
        after: _lifecycle(),
      );
      if (message != null) context.showInfoSnackBar(message);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<RemoteConnectionStatus>(linkStatusProvider, _onStatus);
    return const SizedBox.shrink();
  }
}
