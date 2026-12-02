import 'skotiq_error.dart' show BackendErrorCategory, SkotiqError;

/// What went wrong, as one [SkotiqError] says it: finer than its
/// [BackendErrorCategory] where the category files two things under one
/// heading (a device that is not there and one that will not connect are
/// both `connection`).
enum SkotiqErrorKind {
  timeout(BackendErrorCategory.timeout),
  notFound(BackendErrorCategory.connection, recoverable: false),
  connection(BackendErrorCategory.connection, reconnect: true),
  permission(BackendErrorCategory.system, recoverable: false),
  busy(BackendErrorCategory.busy),
  hardware(BackendErrorCategory.hardware),
  invalid(BackendErrorCategory.validation, recoverable: false),
  unsupported(BackendErrorCategory.unsupported, recoverable: false),
  imaging(BackendErrorCategory.imaging),
  io(BackendErrorCategory.io),
  sequence(BackendErrorCategory.sequence),
  driver(BackendErrorCategory.driver),
  system(BackendErrorCategory.system),

  /// The operation was canceled: stopped on purpose, not broken. Filed under
  /// whatever category the operation's own errors are.
  canceled(BackendErrorCategory.system),
  unknown(BackendErrorCategory.unknown);

  const SkotiqErrorKind(
    this.category, {
    this.recoverable = true,
    this.reconnect = false,
  });

  /// The kind an error filed under [category] has when nothing says more.
  static SkotiqErrorKind of(BackendErrorCategory category) =>
      switch (category) {
        BackendErrorCategory.connection => connection,
        BackendErrorCategory.hardware => hardware,
        BackendErrorCategory.timeout => timeout,
        BackendErrorCategory.validation => invalid,
        BackendErrorCategory.unsupported => unsupported,
        BackendErrorCategory.busy => busy,
        BackendErrorCategory.imaging => imaging,
        BackendErrorCategory.io => io,
        BackendErrorCategory.sequence => sequence,
        BackendErrorCategory.driver => driver,
        BackendErrorCategory.system => system,
        BackendErrorCategory.unknown => unknown,
      };

  /// The category an error of this kind is filed under.
  final BackendErrorCategory category;

  /// Trying again can work: everything but a refusal (not there, not
  /// allowed) and a request that cannot succeed as asked (invalid,
  /// unsupported), for an error whose text is all there is to go by.
  final bool recoverable;

  /// Reconnecting the device can help, for an error read from its text.
  final bool reconnect;
}

/// The one reading of error text, for an error that carries no kind of its
/// own: a Dart exception, or a plain message from the native side or a host.
/// Only [SkotiqError.fromString] calls it. A reworded native message changes
/// here and nowhere else.
SkotiqErrorKind classifyErrorText(String text) {
  final lower = text.toLowerCase();
  bool says(List<String> words) => words.any(lower.contains);
  if (says(const ['timeout', 'timed out'])) return SkotiqErrorKind.timeout;
  if (says(const ['not found', 'notfound'])) return SkotiqErrorKind.notFound;
  if (says(const [
    'not connected',
    'disconnected',
    'connection',
    'failed to connect',
    'could not connect',
    'unable to connect',
    'cannot connect',
  ])) {
    return SkotiqErrorKind.connection;
  }
  if (says(const ['permission', 'denied'])) return SkotiqErrorKind.permission;
  if (says(const ['busy'])) return SkotiqErrorKind.busy;
  if (says(const ['hardware', 'communication error'])) {
    return SkotiqErrorKind.hardware;
  }
  if (says(const ['invalid', 'out of range'])) return SkotiqErrorKind.invalid;
  if (says(const ['not supported', 'unsupported'])) {
    return SkotiqErrorKind.unsupported;
  }
  if (says(const ['exposure', 'camera', 'image'])) {
    return SkotiqErrorKind.imaging;
  }
  if (says(const ['ascom', 'alpaca', 'indi', 'driver'])) {
    return SkotiqErrorKind.driver;
  }
  return SkotiqErrorKind.unknown;
}
