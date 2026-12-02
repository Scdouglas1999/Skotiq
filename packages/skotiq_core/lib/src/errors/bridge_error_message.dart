/// The bridge's error read once, as the core [SkotiqError].
///
/// The bridge error carries a kind, the device it concerns, whether a retry
/// can help and the driver's or operation's own words. Its `toString()` is a
/// debug rendering; [skotiqErrorFromBridge] is the one switch over the kind:
/// a new Rust kind lands here and nowhere else in Dart.
///
/// UI packages reach this through `package:skotiq_core`; the bridge stays
/// an implementation detail of the backend layer (architecture §1).
library;

import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;

import 'skotiq_error.dart';
import 'skotiq_error_kind.dart';

/// [error] as the core error: its category, whether trying again or
/// reconnecting can help, the technical message, the sentence a person reads
/// ([SkotiqError.userMessage]) and the sentence the driver authored
/// ([SkotiqError.reason]).
SkotiqError skotiqErrorFromBridge(bridge.SkotiqError error) {
  final (:core, :shown, sentence: _) = _bridgeErrorTexts(error);
  return SkotiqError(
    category: core.category,
    kind: core.kind,
    message: core.message,
    userMessage: shown,
    isRecoverable: core.isRecoverable,
    shouldReconnect: core.shouldReconnect,
    deviceId: core.deviceId,
    reason: core.reason,
  );
}

/// A device's report of a failure of [kind], told in [told]: the kind,
/// category and reconnect advice a bridge error of [kind] has, in the words
/// the report gives.
SkotiqError skotiqErrorOfReport(
  bridge.ErrorKind kind,
  String told, {
  String? deviceId,
}) {
  final (:core, shown: _, sentence: _) = _bridgeErrorTexts(
    bridge.SkotiqError(
      kind: kind,
      message: told,
      deviceId: deviceId,
      retryable: true,
    ),
  );
  return SkotiqError(
    category: core.category,
    kind: core.kind,
    message: core.message,
    userMessage: told,
    isRecoverable: core.isRecoverable,
    shouldReconnect: core.shouldReconnect,
    deviceId: core.deviceId,
    reason: core.reason,
  );
}

/// The sentence the imaging host puts in its reply to a remote client for
/// [error].
String bridgeErrorSentence(bridge.SkotiqError error) =>
    _bridgeErrorTexts(error).sentence;

/// A bridge error as the core error ([core]), the sentence the host sends a
/// remote client ([sentence]) and the one this app shows ([shown]).
typedef _BridgeErrorTexts = ({SkotiqError core, String sentence, String shown});

/// The one table over the bridge's error kinds: each kind as the core error
/// and the sentence it is told in. A rewording lands here.
_BridgeErrorTexts _bridgeErrorTexts(bridge.SkotiqError error) {
  final bridge.SkotiqError(:kind, :message, :retryable) = error;
  // The device the failure concerns; null where the driver named none.
  final id = error.deviceId == null || error.deviceId!.isEmpty
      ? null
      : error.deviceId;
  // `<id> - ` before the driver's words in the technical text.
  final idDash = id == null ? '' : '$id - ';
  _BridgeErrorTexts told(SkotiqError core, String sentence) =>
      (core: core, sentence: sentence, shown: sentence);
  // A kind whose published sentence is only the driver's payload (often a
  // bare token: "slew") is shown with the words that say what failed:
  // [shown], or the technical message.
  _BridgeErrorTexts payloadOnly(
    SkotiqError core,
    String sentence, {
    String? shown,
  }) => (core: core, sentence: sentence, shown: shown ?? core.message);
  // A kind whose payload is the driver's own sentence is shown as published
  // unless the driver gave none.
  _BridgeErrorTexts driverSentence(SkotiqError core, {String? shown}) =>
      message.trim().isEmpty
      ? payloadOnly(core, message, shown: shown)
      : told(core, message);
  String scoped(String sentence) =>
      id == null ? sentence : '$sentence (device $id)';
  SkotiqError core(
    BackendErrorCategory category,
    String text, {
    SkotiqErrorKind? kind,
    bool shouldReconnect = false,
    bool withDevice = false,
    String? reason,
  }) => SkotiqError(
    category: category,
    kind: kind,
    message: text,
    isRecoverable: retryable,
    shouldReconnect: shouldReconnect,
    deviceId: withDevice ? id : null,
    reason: reason,
  );
  const connection = BackendErrorCategory.connection;
  const validation = BackendErrorCategory.validation;
  const imaging = BackendErrorCategory.imaging;
  const system = BackendErrorCategory.system;
  const io = BackendErrorCategory.io;
  const busy = BackendErrorCategory.busy;
  // The device is named by its id; with none named, the driver's own
  // sentence says what is not connected.
  final notConnected = id == null ? message : "'$id' is not connected";
  SkotiqError failed() =>
      core(system, 'Operation failed: $message', reason: message);
  SkotiqError canceled() =>
      core(system, 'Operation cancelled', kind: SkotiqErrorKind.canceled);
  return switch (kind) {
    bridge.ErrorKind.deviceNotFound => told(
      core(
        connection,
        'Device not found: $message',
        kind: SkotiqErrorKind.notFound,
        withDevice: true,
        reason: "Device '$message' was not found",
      ),
      'Device not found: $message',
    ),
    bridge.ErrorKind.connectionFailed => told(
      core(
        connection,
        'Device connection failed: $idDash$message',
        shouldReconnect: true,
        withDevice: true,
        reason: message,
      ),
      id == null
          ? 'Could not connect: $message'
          : 'Could not connect to $id: $message',
    ),
    bridge.ErrorKind.notConnected => told(
      core(
        connection,
        id == null || id == message
            ? 'Device not connected: $message'
            : 'Device not connected: $id - $message',
        shouldReconnect: true,
        withDevice: true,
        reason: notConnected,
      ),
      notConnected,
    ),
    bridge.ErrorKind.disconnected => told(
      core(
        connection,
        'Device disconnected unexpectedly: $idDash$message',
        shouldReconnect: true,
        withDevice: true,
        reason: message,
      ),
      id == null
          ? 'A device disconnected: $message'
          : 'Device $id disconnected: $message',
    ),
    bridge.ErrorKind.hardware => told(
      core(
        BackendErrorCategory.hardware,
        'Hardware error: $idDash$message',
        withDevice: true,
        reason: message,
      ),
      id == null
          ? 'Hardware error: $message'
          : 'Hardware error on $id: $message',
    ),
    // A timeout on one device carries the whole sentence ("cam timed out
    // after 30s during download"); a bare one only the operation.
    bridge.ErrorKind.timeout when id != null => told(
      core(
        BackendErrorCategory.timeout,
        'Operation timed out: $message',
        withDevice: true,
      ),
      message,
    ),
    bridge.ErrorKind.timeout => payloadOnly(
      core(
        BackendErrorCategory.timeout,
        'Operation timed out: $message',
        reason: message,
      ),
      message,
    ),
    bridge.ErrorKind.invalidParameter => payloadOnly(
      core(validation, 'Invalid parameter: $message', reason: message),
      message,
    ),
    bridge.ErrorKind.invalidInput || bridge.ErrorKind.lightLeak => payloadOnly(
      core(validation, 'Invalid input: $message', reason: message),
      message,
    ),
    bridge.ErrorKind.invalidDeviceId => told(
      core(
        validation,
        'Invalid device ID: $idDash$message',
        withDevice: true,
        reason: message,
      ),
      scoped(message),
    ),
    bridge.ErrorKind.notSupported => payloadOnly(
      core(
        BackendErrorCategory.unsupported,
        id == null
            ? 'Operation not supported: $message'
            : 'Operation not supported: $message on device $id',
        withDevice: true,
        reason: id == null
            ? 'Not supported: $message'
            : "'$id' does not support $message",
      ),
      scoped(message),
      shown: id == null
          ? 'Not supported: $message'
          : "'$id' does not support: $message",
    ),
    bridge.ErrorKind.busy => told(
      core(
        busy,
        'Device busy: $idDash$message',
        withDevice: true,
        reason: id == null
            ? 'The device is busy with $message'
            : "'$id' is busy with $message",
      ),
      id == null ? 'The device is busy: $message' : '$id is busy: $message',
    ),
    bridge.ErrorKind.invalidState => told(
      core(busy, message, reason: message),
      message,
    ),
    bridge.ErrorKind.runStillPaused => told(
      core(
        system,
        'Operation failed: The run is still paused: $message.',
        reason: 'The run is still paused: $message.',
      ),
      'The run is still paused: $message.',
    ),
    bridge.ErrorKind.image => payloadOnly(
      core(imaging, 'Image error: $message', reason: message),
      message,
    ),
    bridge.ErrorKind.liveStackMisaligned ||
    bridge.ErrorKind.liveStackOtherFilter ||
    bridge.ErrorKind.liveStackUnreadable ||
    bridge.ErrorKind.liveStackTooFewReferenceStars => payloadOnly(
      core(imaging, 'Image error: $message', reason: message),
      message,
    ),
    bridge.ErrorKind.noImageAvailable => told(
      core(imaging, 'No image available'),
      'No image is available yet — capture an exposure first',
    ),
    bridge.ErrorKind.exposureCancelled => told(canceled(), 'Exposure canceled'),
    bridge.ErrorKind.exposureFailed => driverSentence(
      core(
        imaging,
        'Exposure failed: $idDash$message',
        withDevice: true,
        reason: message,
      ),
      shown: id == null ? 'Exposure failed' : "Exposure failed on '$id'",
    ),
    bridge.ErrorKind.io => payloadOnly(
      core(io, 'I/O error: $message', reason: message),
      message,
    ),
    bridge.ErrorKind.serialization => payloadOnly(
      core(io, 'Serialization error: $message', reason: message),
      message,
    ),
    bridge.ErrorKind.internal => payloadOnly(
      core(system, 'Internal error: $message', reason: message),
      message,
    ),
    bridge.ErrorKind.cancelled => told(canceled(), 'Operation canceled'),
    bridge.ErrorKind.runtimeInitFailed => payloadOnly(
      core(system, 'Runtime initialization failed: $message', reason: message),
      message,
    ),
    bridge.ErrorKind.operationFailed ||
    bridge.ErrorKind.noLockPosition ||
    bridge.ErrorKind.noStarSelected ||
    bridge.ErrorKind.noGuideStarFound ||
    bridge.ErrorKind.executorNotIdle ||
    bridge.ErrorKind.noSequenceLoaded ||
    bridge.ErrorKind.runHeldByAction ||
    bridge.ErrorKind.depthLockNoSuchGoal ||
    bridge.ErrorKind.depthLockStaleRevision ||
    bridge.ErrorKind.depthLockUnavailable => driverSentence(failed()),
  };
}

/// The authored text inside a bridge `SkotiqError` ([SkotiqError.reason]).
///
/// Returns null when [error] is not a bridge error, and for the kinds that
/// carry no sentence of their own (`cancelled`, `noImageAvailable`, a device
/// timeout): the caller renders those itself.
String? bridgeErrorMessage(Object error) =>
    error is bridge.SkotiqError ? skotiqErrorFromBridge(error).reason : null;

/// The reply of a bridge JSON entry point. A failure is thrown as its words
/// alone, the String these entry points failed with before they carried a
/// kind, so the readers of those words keep reading them. A canceled call is
/// thrown as the bridge error itself: its kind, not its words, says the work
/// was stopped.
Future<String> bridgeJsonReply(Future<String> Function() call) async {
  try {
    return await call();
  } on bridge.SkotiqError catch (e, stack) {
    if (e.kind == bridge.ErrorKind.cancelled) rethrow;
    Error.throwWithStackTrace(e.message, stack);
  }
}
