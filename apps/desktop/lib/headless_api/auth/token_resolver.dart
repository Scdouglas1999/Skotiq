import 'dart:collection';

import '../auth_policy.dart';
import '../bounded_window.dart';
import 'timing.dart';

/// Resolves bearer tokens to their [HeadlessAuthGrant] using constant-time
/// comparison and a token-bucket rate limiter on comparison failures.
///
/// Why: A naive `Map[token]` lookup leaks per-character timing because Dart's
/// String hashCode comparisons short-circuit. We iterate the full token table
/// and XOR-compare in constant time. The failure rate-limiter prevents the
/// O(N*L) loop from being weaponised into a CPU exhaustion vector by an
/// attacker spamming bad tokens.
class TokenResolver {
  final UnmodifiableMapView<String, HeadlessAuthGrant> _tokensByValue;
  final int maxFailuresPerWindow;
  final Duration failureWindow;
  final DateTime Function() _now;

  final RecencyBoundedMap<String, SlidingWindow> _failures = RecencyBoundedMap(
    maxEntries: 1024,
  );

  TokenResolver({
    required Map<String, HeadlessAuthGrant> tokensByValue,
    this.maxFailuresPerWindow = 30,
    this.failureWindow = const Duration(minutes: 1),
    DateTime Function()? now,
  }) : _tokensByValue = UnmodifiableMapView<String, HeadlessAuthGrant>(
         tokensByValue,
       ),
       _now = now ?? DateTime.now;

  /// Resolve [presented] to a grant using constant-time comparison.
  /// Returns `null` if the token is missing, empty, or no match found.
  HeadlessAuthGrant? resolve(String? presented) {
    if (presented == null || presented.isEmpty) {
      return null;
    }
    HeadlessAuthGrant? matched;
    // Iterate the full map; do not break early so timing is independent of
    // which entry (if any) matched.
    for (final entry in _tokensByValue.entries) {
      if (constantTimeCompareStrings(entry.key, presented)) {
        matched = entry.value;
      }
    }
    return matched;
  }

  /// Returns true iff [clientKey] is currently rate-limited from making
  /// further token-comparison attempts.
  bool isRateLimited(String clientKey) {
    final failures = _failures[clientKey];
    if (failures == null) return false;
    failures.prune(_now());
    return failures.count >= maxFailuresPerWindow;
  }

  void recordFailure(String clientKey) {
    final now = _now();
    final failures =
        _failures.remove(clientKey) ?? SlidingWindow(failureWindow);
    failures
      ..prune(now)
      ..add(now);
    _failures[clientKey] = failures;
  }

  /// Clears failure tracking for [clientKey] (e.g. after a success).
  void clearFailures(String clientKey) {
    _failures.remove(clientKey);
  }
}
