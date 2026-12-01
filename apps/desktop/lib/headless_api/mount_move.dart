import 'dart:async';

import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart'
    show
        RigHeld,
        RigRead,
        sendManualCommand,
        sequenceExecutionStateProvider,
        sequencerBackendProvider;
import 'package:skotiq_core/utils.dart' show Log;

import 'handlers/rig_busy.dart';
import 'validation.dart';

/// Whether the caller of a GoTo route accepted moving with the guider not
/// answering.
bool guiderSilentOk(Map<String, dynamic> payload) =>
    optionalBool(payload, GuiderForMove.silentOkKey) ?? false;

/// Runs a mount [move] ("GoTo", "park", "home") an API caller asked for and
/// returns what its answer says about the guider ([GuiderForMove]): the
/// `guider` field, and a `notice` when the move went ahead with the guider
/// silent. A GoTo refused because the guider does not answer is a 409 with
/// the code `guider_not_answering`.
Future<Map<String, Object>> mountMoveFields(
  String move,
  Future<GuiderForMove> Function() run,
) async {
  final GuiderForMove guider;
  try {
    guider = await run();
  } on GuiderNotAnsweringException catch (e) {
    throw HandlerFailure(
      code: GuiderNotAnsweringException.code,
      statusCode: 409,
      message:
          '${GuiderNotAnsweringException.message} Send '
          '"${GuiderForMove.silentOkKey}": true to move anyway.',
      details: {if (e.reason != null) 'reason': e.reason},
    );
  }
  final notice = guider.noticeFor(move);
  return {
    GuiderForMove.responseKey: guider.wire,
    if (notice != null) 'notice': notice,
  };
}

/// A GoTo an API caller asked for, as [mountMoveFields] runs it, refused
/// with a 409 `rig_busy` while the run drives the rig, as every manual slew
/// is. The route answers once the driver accepts the slew. A paused run is
/// held for the GoTo until [untilStopped] completes, so nothing resumes it
/// while the mount is still moving.
Future<Map<String, Object>> goToFields(
  RigRead read,
  Future<GuiderForMove> Function() run, {
  required Future<void> Function() untilStopped,
}) async {
  final answered = Completer<Map<String, Object>>();
  final command = sendManualCommand(read, RigActivity.slew, () async {
    final watch =
        read(sequenceExecutionStateProvider) == SequenceExecutionState.paused;
    answered.complete(await mountMoveFields('GoTo', run));
    if (!watch) return;
    try {
      await untilStopped();
    } catch (error) {
      Log.warning(
        'Could not watch a GoTo end; the paused run is released',
        source: 'MountMove',
        error: error,
      );
    }
  }, holdsRunOn: read(sequencerBackendProvider));
  unawaited(
    command.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        if (!answered.isCompleted) answered.completeError(error, stack);
      },
    ),
  );
  try {
    return await answered.future;
  } on RigHeld catch (held) {
    throw commandRefused(held);
  }
}

/// Completes once [deviceId] has stopped moving: `Slewing` read false on
/// [idleReads] reads in a row, after it read true or after [startGrace] for
/// a driver slow to raise it. Gives up at [timeout], when the mount says it
/// is disconnected, or after [maxReadFailures] failed reads in a row.
Future<void> mountStopped(
  DeviceBackend backend,
  String deviceId, {
  Duration poll = const Duration(milliseconds: 500),
  Duration startGrace = const Duration(seconds: 2),
  Duration timeout = const Duration(minutes: 5),
  int idleReads = 2,
  int maxReadFailures = 6,
  Future<void> Function(Duration) delay = Future<void>.delayed,
}) async {
  var elapsed = Duration.zero;
  var moved = false;
  var idle = 0;
  var failures = 0;
  while (elapsed < timeout) {
    await delay(poll);
    elapsed += poll;
    final MountStatus status;
    try {
      status = await backend.getMountStatus(deviceId);
    } catch (_) {
      if (++failures >= maxReadFailures) return;
      continue;
    }
    failures = 0;
    if (!status.connected) return;
    if (status.slewing) {
      moved = true;
      idle = 0;
      continue;
    }
    idle++;
    if (idle >= idleReads && (moved || elapsed >= startGrace)) return;
  }
}
