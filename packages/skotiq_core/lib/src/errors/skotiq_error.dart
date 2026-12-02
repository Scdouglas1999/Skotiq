/// The one Dart error type: what failed, of which kind, and whether trying
/// again or reconnecting can help. A native error becomes one in
/// `skotiqErrorFromBridge`, text with no type of its own in
/// [SkotiqError.fromString], and Skotiq's own Dart code raises the kinds in
/// `skotiq_exception.dart`.
library;

import 'package:skotiq_remote_protocol/wire.dart'
    show LinkVersion, LinkVersionMismatch;
import 'skotiq_error_kind.dart';

/// The heading an error is filed under; its [SkotiqErrorKind] can say more.
enum BackendErrorCategory {
  connection,
  hardware,
  timeout,
  validation,
  unsupported,
  busy,
  imaging,
  io,
  sequence,

  /// A driver's own failure (ASCOM, Alpaca, INDI, a vendor SDK).
  driver,
  system,
  unknown,
}

class SkotiqError implements Exception {
  final BackendErrorCategory category;

  final SkotiqErrorKind? _kind;

  /// The technical text, for the log.
  final String message;

  /// The sentence a person reads.
  final String userMessage;

  /// Trying the same thing again can work.
  final bool isRecoverable;

  /// Reconnecting the device can help.
  final bool shouldReconnect;

  final String? deviceId;

  /// The driver's own error code (ASCOM, Alpaca, a vendor SDK).
  final int? errorCode;

  /// The sentence the driver or host authored, when the error carries one
  /// that says more than [userMessage] ("No Alpaca server answered on port
  /// 11111"). Null when the error's meaning is in values only.
  final String? reason;

  /// [kind] says more than [category] where it can; it is one of the
  /// category's kinds, or [SkotiqErrorKind.canceled].
  const SkotiqError({
    required this.category,
    SkotiqErrorKind? kind,
    required this.message,
    String? userMessage,
    this.isRecoverable = false,
    this.shouldReconnect = false,
    this.deviceId,
    this.errorCode,
    this.reason,
  }) : _kind = kind,
       userMessage = userMessage ?? message;

  /// An error that carries no kind of its own (a Dart exception, a plain
  /// native or host message), classified from its text. The one reading of
  /// error text: `DeviceError.fromException` and the FFI backend's fallback
  /// both come here.
  factory SkotiqError.fromString(String message) {
    final kind = classifyErrorText(message);
    final deviceMatch = RegExp(
      r'device:\s*(\S+)',
      caseSensitive: false,
    ).firstMatch(message);
    return SkotiqError(
      category: kind.category,
      kind: kind,
      message: message,
      isRecoverable: kind.recoverable,
      shouldReconnect: kind.reconnect,
      deviceId: deviceMatch?.group(1),
    );
  }

  /// What went wrong: the kind the error was raised with, else its
  /// category's.
  SkotiqErrorKind get kind => _kind ?? SkotiqErrorKind.of(category);

  bool get isTimeout => category == BackendErrorCategory.timeout;

  /// The operation was canceled: by its kind, or for an error that arrived
  /// as text alone, by its words.
  bool get isCancellation =>
      _kind == SkotiqErrorKind.canceled || saysCanceled(message);

  @override
  String toString() => message;
}

/// True when [text] says an operation was canceled, in either spelling.
/// The one reading of a cancellation from text, for errors that arrive
/// without a type (a host's message, a native string).
bool saysCanceled(String text) {
  final lower = text.toLowerCase();
  return lower.contains('cancelled') || lower.contains('canceled');
}

/// A fail-closed, terminal server-identity error: the host we connected to
/// advertised a fingerprint that does not match the one the client pinned
/// (or advertised none while a pin was required).
///
/// This is deliberately a distinct type so the network backend can treat it
/// as *terminal* — unlike an ordinary [BackendErrorCategory.connection]
/// failure, a mismatched identity must NOT trigger the exponential-backoff
/// reconnect loop (that would keep re-contacting a host whose identity we
/// cannot verify — a potential man-in-the-middle). The connection is refused
/// and surfaced to the operator as an unrecoverable identity error so they can
/// re-pair if they intentionally changed servers. See the `pinnedFingerprint`
/// contract on `NetworkBackend`.
class ServerIdentityMismatchError extends SkotiqError {
  /// The fingerprint the client pinned (the one the operator paired with).
  final String expectedFingerprint;

  /// The fingerprint the live server advertised, or `null` when the server
  /// advertised none at all (also a fail-closed rejection — an attacker could
  /// otherwise downgrade by simply omitting the field).
  final String? actualFingerprint;

  const ServerIdentityMismatchError({
    required super.message,
    required this.expectedFingerprint,
    required this.actualFingerprint,
    super.userMessage,
  }) : super(
         category: BackendErrorCategory.connection,
         // Identity mismatch is terminal: never auto-retry/reconnect to a host
         // we cannot positively identify.
         isRecoverable: false,
         shouldReconnect: false,
       );
}

/// The host runs another Skotiq release than this client, so the client does
/// not link ([LinkVersion]). Terminal until one side is updated: reconnecting
/// cannot help.
class HostVersionMismatchError extends SkotiqError {
  HostVersionMismatchError(this.mismatch)
    : super(
        category: BackendErrorCategory.connection,
        message: 'Host version mismatch: ${mismatch.message}',
        userMessage: mismatch.message,
        isRecoverable: false,
        shouldReconnect: false,
      );

  final LinkVersionMismatch mismatch;
}
