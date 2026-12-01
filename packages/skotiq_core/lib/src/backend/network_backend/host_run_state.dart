part of '../network_backend.dart';

/// What a linked imaging host is running: the plan this client puts in its
/// editor, its run (to stop it) and its recent events.
class HostRunState extends _HostDomain {
  HostRunState(super.link);

  /// Remote-only: put this client's open plan into the host's sequence
  /// editor, so the host runs and mirrors the plan the operator sees here.
  ///
  /// [sequence] null closes the host's editor. [isDirty] carries whether the
  /// plan has changes not yet saved to the library. Throws when the host
  /// refuses, for example while its run holds the editor (409).
  Future<void> putOpenEditorSequence(
    Map<String, dynamic>? sequence, {
    int? databaseId,
    required bool isDirty,
  }) async {
    await _put(
      SequencerApi.putEditorSequence,
      body: <String, dynamic>{
        'open': sequence != null,
        if (sequence != null) 'sequence': sequence,
        if (databaseId != null) 'databaseId': databaseId,
        'isDirty': isDirty,
      },
    );
  }

  /// Remote-only: stop the host's run through its own executor, keeping or
  /// discarding its resume point as the operator chose.
  /// Remote-only: start the host's run, carrying the operator's per-target
  /// handoff choices. The host applies them before its own seed.
  Future<void> sequencerStartOnHost({
    Map<String, String> handoffDecisions = const {},
    bool ignoreUnavailableHistory = false,
  }) async {
    await _post(
      SequencerApi.start,
      body: <String, dynamic>{
        'handoffDecisions': handoffDecisions,
        'ignoreUnavailableHistory': ignoreUnavailableHistory,
      },
    );
  }

  Future<void> sequencerStopOnHost({required bool preserveCheckpoint}) async {
    await _post(
      SequencerApi.stop,
      body: <String, dynamic>{'preserveCheckpoint': preserveCheckpoint},
    );
  }

  /// The host's newest log-worthy events from before this client connected,
  /// oldest first.
  Future<List<SkotiqEvent>> getHostRecentEvents({int limit = 100}) async {
    final response = await _get(
      RuntimeStateApi.recentEvents,
      query: {'limit': limit},
    );
    final raw = response['events'];
    if (raw is! List) {
      throw const FormatException('runtime/recent-events has no events list');
    }
    final events = <SkotiqEvent>[];
    for (final item in raw.whereType<Map>()) {
      try {
        events.add(SkotiqEvent.fromWireJson(Map<String, dynamic>.from(item)));
      } on FormatException {
        continue;
      }
    }
    return events;
  }
}
