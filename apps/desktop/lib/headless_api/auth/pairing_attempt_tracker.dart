import '../bounded_window.dart';

/// Failed pairing attempts per client, with a lockout after too many.
///
/// An unauthenticated caller can pair from any source address, so the clients
/// are held in a [RecencyBoundedMap] of [maxClients].
class PairingAttemptTracker {
  final int maxClients;
  final int maxFailuresPerWindow;
  final Duration failureWindow;
  final Duration lockoutDuration;
  final DateTime Function() _now;

  final RecencyBoundedMap<String, _PairingAttemptState> _attempts;

  PairingAttemptTracker({
    this.maxClients = 1024,
    this.maxFailuresPerWindow = 5,
    this.failureWindow = const Duration(minutes: 10),
    this.lockoutDuration = const Duration(minutes: 10),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       _attempts = RecencyBoundedMap(maxEntries: maxClients);

  /// Returns the [Duration] until [clientKey] may attempt again, or `null`
  /// if it is currently allowed.
  Duration? retryAfter(String clientKey) {
    final state = _attempts[clientKey];
    if (state == null) {
      return null;
    }

    final now = _now();
    state.prune(now);

    final lockedUntil = state.lockedUntil;
    if (lockedUntil == null) {
      if (state.isEmpty) {
        _attempts.remove(clientKey);
      } else {
        _attempts[clientKey] = state;
      }
      return null;
    }

    if (now.isAfter(lockedUntil)) {
      _attempts.remove(clientKey);
      return null;
    }

    _attempts[clientKey] = state;
    return lockedUntil.difference(now);
  }

  /// Records a failed pairing attempt for [clientKey]. After
  /// [maxFailuresPerWindow] failures within [failureWindow] the client is
  /// locked out for [lockoutDuration].
  void recordFailure(String clientKey) {
    final now = _now();
    final state =
        _attempts.remove(clientKey) ?? _PairingAttemptState(failureWindow);
    state.prune(now);
    state.failures.add(now);

    if (state.failures.count >= maxFailuresPerWindow) {
      state.lockedUntil = now.add(lockoutDuration);
      state.failures.clear();
    }

    _attempts[clientKey] = state;
  }

  /// Clears all failure history for [clientKey] (e.g. after a success).
  void clear(String clientKey) {
    _attempts.remove(clientKey);
  }

  /// Visible for testing.
  int get clientCount => _attempts.length;
}

class _PairingAttemptState {
  _PairingAttemptState(Duration failureWindow)
    : failures = SlidingWindow(failureWindow);

  final SlidingWindow failures;
  DateTime? lockedUntil;

  void prune(DateTime now) {
    failures.prune(now);
    final until = lockedUntil;
    if (until != null && now.isAfter(until)) {
      lockedUntil = null;
    }
  }

  bool get isEmpty => failures.isEmpty && lockedUntil == null;
}
