// The operator slot of the headless API server.
//
// One client at a time may hold the slot; the others stay viewers until they
// take over. While the slot is held, a route declared `sessionOwner` answers
// 409 to anyone but the holder. A client is named by its request identity:
// the digest of the token it authenticated with (the raw token is never
// kept). The slot lives in memory; a restart clears it.

import 'dart:async';

import 'package:skotiq_core/models.dart';
import 'package:skotiq_remote_protocol/wire.dart' show SessionOwnershipEvent;

/// Snapshot of the current operator. Immutable; manager rebuilds a new
/// snapshot on every claim/release/heartbeat.
class SessionOwner {
  /// The request identity of the holder (see the file header).
  final String identity;

  /// Client-provided device id (UUID, MAC, hostname...). Optional —
  /// presented to the displaced client so it can show "Pixel 7" instead
  /// of an opaque token. Caller-supplied: do not trust for any auth gate.
  final String? clientId;

  /// Human-readable name. Used in the take-over event and the status
  /// endpoint's response so the UI can render "Tablet took over".
  final String? clientName;

  final DateTime claimedAt;

  /// The holder's last request to a `sessionOwner` route or the slot itself.
  /// The sweep releases a holder idle past the timeout.
  final DateTime lastSeenAt;

  const SessionOwner({
    required this.identity,
    required this.clientId,
    required this.clientName,
    required this.claimedAt,
    required this.lastSeenAt,
  });

  SessionOwner _copyWith({DateTime? lastSeenAt}) {
    return SessionOwner(
      identity: identity,
      clientId: clientId,
      clientName: clientName,
      claimedAt: claimedAt,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
    );
  }

  /// Wire-format JSON used by REST responses + WS events. The identity is
  /// not sent.
  Map<String, Object?> toJson() => {
    if (clientId != null) 'clientId': clientId,
    if (clientName != null) 'clientName': clientName,
    'claimedAt': claimedAt.toUtc().toIso8601String(),
    'lastSeenAt': lastSeenAt.toUtc().toIso8601String(),
  };
}

/// Owner state machine.
///
/// Thread safety: single-threaded Dart event loop. The manager mutates
/// `_current` synchronously between event-loop turns; there is no
/// observable interleaving.
class SessionOwnershipManager {
  /// Time without a heartbeat before the slot is auto-released. Default
  /// 5 minutes — long enough for a phone to background briefly without
  /// losing control, short enough that a forgotten tablet doesn't lock
  /// out the rig for the night.
  final Duration heartbeatTimeout;

  /// Pluggable clock for tests.
  final DateTime Function() _now;

  /// Sink the manager calls on every ownership transition. Wired by
  /// [HeadlessApiServer] to broadcastEvent so OwnershipClaimed /
  /// TakenOver / Released / AutoReleased frames fan out to every
  /// connected client.
  final void Function(SkotiqEvent event) _emitEvent;

  SessionOwner? _current;
  Timer? _sweepTimer;

  /// How often we sweep for an idle owner. Faster than the timeout to
  /// keep the auto-release latency bounded.
  Duration get sweepInterval => Duration(
    milliseconds: (heartbeatTimeout.inMilliseconds ~/ 5).clamp(1000, 60000),
  );

  final StreamController<SessionOwner?> _changes =
      StreamController<SessionOwner?>.broadcast(sync: true);

  SessionOwnershipManager({
    required void Function(SkotiqEvent event) emitEvent,
    this.heartbeatTimeout = const Duration(minutes: 5),
    DateTime Function()? now,
  }) : _emitEvent = emitEvent,
       _now = now ?? DateTime.now;

  /// Current operator snapshot, or null when the slot is open.
  SessionOwner? get current => _current;

  /// Stream of snapshots emitted on every claim/release/take-over.
  Stream<SessionOwner?> get changes => _changes.stream;

  bool isOwner(String identity) => _current?.identity == identity;

  /// Marks the holder seen now. Silent for anyone else. Emits no event: status
  /// reads take `lastSeenAt` off the snapshot.
  void touchHeartbeat(String identity) {
    final owner = _current;
    if (owner == null || owner.identity != identity) return;
    _current = owner._copyWith(lastSeenAt: _now());
  }

  /// Attempt to claim the operator slot. Returns the resulting owner if
  /// the slot was free (or if [identity] already owns the slot — idempotent
  /// re-claim is a no-op). Returns null when another client holds the
  /// slot; the caller turns that into a 409 response.
  SessionOwner? claim({
    required String identity,
    String? clientId,
    String? clientName,
  }) {
    final existing = _current;
    if (existing != null) {
      if (existing.identity == identity) {
        // The holder re-claiming refreshes its heartbeat and its name.
        final refreshed = SessionOwner(
          identity: identity,
          clientId: clientId ?? existing.clientId,
          clientName: clientName ?? existing.clientName,
          claimedAt: existing.claimedAt,
          lastSeenAt: _now(),
        );
        _current = refreshed;
        return refreshed;
      }
      return null; // Slot taken by a different client.
    }
    final owner = SessionOwner(
      identity: identity,
      clientId: clientId,
      clientName: clientName,
      claimedAt: _now(),
      lastSeenAt: _now(),
    );
    _current = owner;
    _emit(SessionOwnershipEvent.claimed, owner, severity: EventSeverity.info);
    _changes.add(owner);
    _ensureSweepTimer();
    return owner;
  }

  /// Forcefully replace the current owner. Always succeeds — any
  /// control-scope client can preempt. Broadcasts an `OwnershipTakenOver`
  /// event so the previous owner's UI can show a displacement toast.
  ///
  /// [reason] is required (caller must explain) and stamped onto the
  /// event payload.
  SessionOwner takeOver({
    required String identity,
    required String reason,
    String? clientId,
    String? clientName,
  }) {
    final previous = _current;
    final owner = SessionOwner(
      identity: identity,
      clientId: clientId,
      clientName: clientName,
      claimedAt: _now(),
      lastSeenAt: _now(),
    );
    _current = owner;
    _emit(
      SessionOwnershipEvent.takenOver,
      owner,
      severity: EventSeverity.warning,
      extraData: {
        'reason': reason,
        if (previous != null)
          'previousOwner': {
            if (previous.clientId != null) 'clientId': previous.clientId,
            if (previous.clientName != null) 'clientName': previous.clientName,
            'claimedAt': previous.claimedAt.toUtc().toIso8601String(),
          },
      },
    );
    _changes.add(owner);
    _ensureSweepTimer();
    return owner;
  }

  /// Voluntary release by the owner. Returns true on success, false if
  /// [identity] is not the current owner (the handler maps that to 403).
  /// Idempotent: releasing an empty slot is a no-op that returns true so
  /// a client retrying after a disconnect does not 403.
  bool release(String identity) {
    final owner = _current;
    if (owner == null) return true;
    if (owner.identity != identity) {
      return false;
    }
    _current = null;
    _emit(SessionOwnershipEvent.released, owner, severity: EventSeverity.info);
    _changes.add(null);
    return true;
  }

  /// Run the auto-release sweep once. Exposed for tests and called from
  /// the periodic [Timer] started by [_ensureSweepTimer].
  void sweepIdle() {
    final owner = _current;
    if (owner == null) return;
    if (_now().difference(owner.lastSeenAt) > heartbeatTimeout) {
      _current = null;
      _emit(
        SessionOwnershipEvent.autoReleased,
        owner,
        severity: EventSeverity.warning,
        extraData: {
          'reason': 'heartbeat_timeout',
          'timeoutSeconds': heartbeatTimeout.inSeconds,
        },
      );
      _changes.add(null);
    }
  }

  void _ensureSweepTimer() {
    if (_sweepTimer != null) return;
    _sweepTimer = Timer.periodic(sweepInterval, (_) => sweepIdle());
  }

  /// Drop the current owner without emitting an event. Used by tests
  /// and by [HeadlessApiServer.stop].
  void clear() {
    _current = null;
    _sweepTimer?.cancel();
    _sweepTimer = null;
  }

  /// Tear down the broadcast controller. Manager is unusable afterwards.
  Future<void> dispose() async {
    clear();
    await _changes.close();
  }

  void _emit(
    SessionOwnershipEvent kind,
    SessionOwner owner, {
    required EventSeverity severity,
    Map<String, Object?>? extraData,
  }) {
    final data = <String, Object?>{
      if (owner.clientId != null) 'clientId': owner.clientId,
      if (owner.clientName != null) 'clientName': owner.clientName,
      'claimedAt': owner.claimedAt.toUtc().toIso8601String(),
      'lastSeenAt': owner.lastSeenAt.toUtc().toIso8601String(),
      if (extraData != null) ...extraData,
    };
    final event = SkotiqEvent(
      timestamp: _now().toUtc().millisecondsSinceEpoch,
      severity: severity,
      category: EventCategory.session,
      eventType: kind.eventType,
      data: data,
    );
    _emitEvent(event);
  }
}
