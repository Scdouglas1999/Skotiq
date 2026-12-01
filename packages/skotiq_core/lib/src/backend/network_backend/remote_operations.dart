part of '../network_backend.dart';

const _defaultJobTimeout = Duration(minutes: 10);
const _defaultJobPollInterval = Duration(seconds: 5);

mixin _NetworkBackendRemoteOperations on NetworkBackendTransport {
  /// Snapshot of a server-side job. Mirrors the wire shape of
  /// `apps/desktop/lib/headless_api/job_manager.dart#Job.toJson`. We
  /// deliberately keep the model loose (no enum for state) so a server
  /// that adds a new state value does not crash an older client; the
  /// caller branches on the string.
  Future<RemoteJob> getJob(String jobId) async {
    final response = await _get(JobApi.getJob, path: {'jobId': jobId});
    return RemoteJob.fromJson(response);
  }

  /// POST /api/jobs/<jobId>/cancel
  Future<void> cancelJob(String jobId) async {
    await _post(JobApi.cancelJob, path: {'jobId': jobId});
  }

  /// Stream WS-broadcast snapshots for a single [jobId]. The stream
  /// terminates when the job reaches a terminal state or when the
  /// underlying event subscription closes (server restart, network
  /// drop). Callers that want to keep observing across reconnects must
  /// re-subscribe after `connectionStateStream` emits `connected`.
  Stream<RemoteJob> watchJob(String jobId) {
    return eventStream
        .where(
          (e) => e.category == EventCategory.job && e.data['jobId'] == jobId,
        )
        .map((e) => RemoteJob.fromEventData(e.data));
  }

  /// Await the terminal state of [jobId]. Returns the final snapshot
  /// (succeeded / failed / cancelled). Polls the snapshot endpoint when
  /// the WS stream is unavailable so we don't deadlock if the operator
  /// is on a flaky link.
  ///
  /// [timeout] caps the wait. The audit's spec recommends:
  ///   * 30 minutes for autofocus
  ///   * 5 minutes for plate solve
  ///   * 10 minutes for center-on-target
  ///   * 5 minutes for mosaic plan
  ///   * 10 minutes for polar alignment
  Future<RemoteJob> awaitJobCompletion(
    String jobId, {
    Duration timeout = _defaultJobTimeout,
    Duration pollInterval = _defaultJobPollInterval,
  }) => followJob(jobId, timeout: timeout, pollInterval: pollInterval);

  /// [awaitJobCompletion] that also hands every snapshot before the end, from
  /// the stream or a poll, to [onUpdate].
  Future<RemoteJob> followJob(
    String jobId, {
    required Duration timeout,
    required Duration pollInterval,
    void Function(RemoteJob snapshot)? onUpdate,
  }) async {
    final initial = await getJob(jobId);
    if (initial.isTerminal) {
      return initial;
    }
    onUpdate?.call(initial);
    final completer = Completer<RemoteJob>();
    StreamSubscription<RemoteJob>? sub;
    Timer? pollTimer;
    Timer? timeoutTimer;
    void finish(RemoteJob job) {
      if (completer.isCompleted) return;
      sub?.cancel();
      pollTimer?.cancel();
      timeoutTimer?.cancel();
      completer.complete(job);
    }

    void observe(RemoteJob snapshot) {
      if (completer.isCompleted) return;
      if (snapshot.isTerminal) {
        finish(snapshot);
      } else {
        onUpdate?.call(snapshot);
      }
    }

    sub = watchJob(jobId).listen(observe);

    // Concurrent poll to catch terminations the WS stream might miss
    // (e.g. when we reconnect after the JobCompleted frame). Use a one-shot
    // timer that reschedules only after the request settles: Timer.periodic
    // would overlap slow host requests and amplify a degraded connection.
    late final Future<void> Function() poll;
    Object? lastPollError;
    void schedulePoll() {
      if (completer.isCompleted) return;
      pollTimer = Timer(pollInterval, () => unawaited(poll()));
    }

    poll = () async {
      if (completer.isCompleted) return;
      try {
        observe(await getJob(jobId));
      } catch (error) {
        // The next tick retries; a timeout names the last failure.
        lastPollError = error;
      } finally {
        schedulePoll();
      }
    };
    schedulePoll();

    timeoutTimer = Timer(timeout, () {
      if (completer.isCompleted) return;
      sub?.cancel();
      pollTimer?.cancel();
      completer.completeError(
        TimeoutException(
          'Job $jobId did not reach a terminal state within $timeout'
          '${lastPollError == null ? '' : '; the last poll failed: $lastPollError'}',
        ),
      );
    });

    return completer.future;
  }

  /// Read the result of either a blocking request or the host's queued job.
  /// Hosts support both modes; a queued acknowledgement is not the result.
  Future<Map<String, dynamic>> awaitOperationResult(
    Map<String, dynamic> response, {
    required String operation,
    required Duration timeout,
  }) async {
    final jobId = response['jobId'] as String?;
    if (jobId == null || jobId.isEmpty) return response;

    final job = await awaitJobCompletion(jobId, timeout: timeout);
    return finishedJobResult(job, operation: operation);
  }

  /// The result of a job that reached its end, or the error its end is.
  Map<String, dynamic> finishedJobResult(
    RemoteJob job, {
    required String operation,
  }) {
    final jobId = job.jobId;
    if (job.state == 'cancelled') {
      throw ImagingException(
        message: '$operation cancelled',
        userMessage: 'The operation was canceled.',
      );
    }
    if (job.state != 'succeeded') {
      final detail = job.error?['message'] ?? job.error?['code'] ?? job.state;
      throw IoException(
        message: '$operation job $jobId ended ${job.state}: $detail',
        userMessage: 'The operation failed on the imaging host.',
      );
    }
    final result = job.result;
    if (result == null) {
      throw ValidationException(
        message: '$operation job $jobId succeeded without a result',
        userMessage: 'The imaging host returned an empty result.',
      );
    }
    return result;
  }

  /// POST /api/session/claim — returns true on success, false when the
  /// slot is already taken.
  Future<bool> claimSession({String? clientName, String? clientId}) async {
    final path = _endpointPath(SessionOwnershipApi.claim, ApiMethod.post);
    final uri = _apiUri(path);
    final headers = _addAuthHeaders({}, endpoint: path);
    headers[HttpHeaders.contentTypeHeader] = 'application/json';
    final response = await _http.post(
      uri,
      headers: headers,
      body: jsonEncode({
        if (clientName != null) 'clientName': clientName,
        if (clientId != null) 'clientId': clientId,
      }),
    );
    if (response.statusCode == 200) {
      return true;
    }
    if (response.statusCode == 409) {
      return false; // Slot taken — caller may decide to take-over.
    }
    throw _errorFromResponse(response.statusCode, response.body, 'POST', path);
  }

  /// POST /api/session/take-over — always succeeds (any control-scope
  /// client can preempt). The previous owner observes the displacement
  /// via the WS event stream.
  Future<void> takeOverSession({
    required String reason,
    String? clientName,
    String? clientId,
  }) async {
    await _post(
      SessionOwnershipApi.takeOver,
      body: {
        'reason': reason,
        if (clientName != null) 'clientName': clientName,
        if (clientId != null) 'clientId': clientId,
      },
    );
  }

  /// POST /api/session/release — voluntary release by the owner. 403 if
  /// called by a non-owner.
  Future<void> releaseSession() async {
    await _post(SessionOwnershipApi.release);
  }

  /// GET /api/session/status — combined snapshot + caller-relative view.
  Future<RemoteSessionStatus> getSessionStatus() async {
    final response = await _get(SessionOwnershipApi.getStatus);
    return RemoteSessionStatus.fromJson(response);
  }

  /// GET /api/system/update/staged — info about the staged update, or
  /// null when nothing is staged.
  Future<RemoteStagedUpdate?> getStagedUpdate() async {
    final response = await _get(UpdateApi.getStaged);
    final raw = response['staged'];
    if (raw == null) return null;
    if (raw is! Map) return null;
    return RemoteStagedUpdate.fromJson(Map<String, dynamic>.from(raw));
  }
}
