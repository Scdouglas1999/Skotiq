part of '../network_backend.dart';

/// Stack & Share on a linked imaging host: the host selects one of its own
/// sessions, stacks it as a `stacking.stack-and-share` job and saves the
/// result in its own history (`HostLiveStack.stackingGetSavedResult`).
class HostStackAndShare extends _HostDomain {
  HostStackAndShare(super.link);

  Future<RemoteJob> followJob(
    String jobId, {
    required Duration timeout,
    required Duration pollInterval,
    void Function(RemoteJob snapshot)? onUpdate,
  }) => _link.followJob(
    jobId,
    timeout: timeout,
    pollInterval: pollInterval,
    onUpdate: onUpdate,
  );

  Future<void> cancelJob(String jobId) => _link.cancelJob(jobId);

  /// A run calibrates and stacks every light of a night.
  static const Duration _runTimeout = Duration(hours: 6);

  /// What a run of the host's [sessionId] under [config] (the wire form of
  /// `StackAndShareConfig`) would stack.
  Future<StackSelectionCounts> stackAndShareSelection(
    int sessionId,
    Map<String, Object?> config,
  ) async {
    final response = await _post(
      StackingApi.shareSelection,
      body: StackAndShareSessionRequest(
        sessionId: sessionId,
        config: config,
      ).toJson(),
    );
    return StackSelectionCounts.fromJson(response);
  }

  /// Run Stack & Share on the host and return the job at its end. Every
  /// snapshot before the end goes to [onUpdate].
  Future<RemoteJob> stackAndShareRun(
    int sessionId,
    Map<String, Object?> config, {
    void Function(RemoteJob snapshot)? onUpdate,
    Duration pollInterval = const Duration(seconds: 2),
  }) async {
    final response = await _post(
      StackingApi.shareRun,
      body: StackAndShareSessionRequest(
        sessionId: sessionId,
        config: config,
      ).toJson(),
      maxAttempts: 1,
    );
    final jobId = requiredString(response, 'jobId', 'POST /api/stacking/share');
    return followJob(
      jobId,
      timeout: _runTimeout,
      pollInterval: pollInterval,
      onUpdate: onUpdate,
    );
  }
}
