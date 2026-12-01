import 'dart:async';

import 'package:skotiq_remote_protocol/codec.dart';
import 'package:skotiq_remote_protocol/wire_models.dart'
    show JobState, RemoteJob, StackAndShareRunDone, StackSelectionCounts;

import '../backend/network_backend.dart' show HostLiveStack, HostStackAndShare;
import '../errors/server_error.dart';
import '../models/backend/stack_and_share_route_bodies.dart';
import '../models/imaging/stack_and_share_models.dart';
import 'stack_and_share_service.dart';
import 'stack_light_selector.dart';
import '../utils/logging_service.dart';

/// Stack & Share where the frames are: this process's stacker on the imaging
/// host ([LocalStackAndShareRunner]), the host's on a linked client
/// ([LinkedStackAndShareRunner]), chosen by `stackAndShareRunnerProvider`.
abstract interface class StackAndShareRunner {
  /// What a run of [sessionId] under [config] would stack. Throws
  /// [NoLightsToStackException] when no light frame of the session qualifies.
  Future<StackSelectionCounts> selection({
    required int sessionId,
    required StackAndShareConfig config,
  });

  /// Stack [sessionId] under [config] and save the result, reporting each
  /// phase and frame to [onProgress]. Once [cancel] is requested the run
  /// ends after the frame in flight with [StackAndShareCanceledException].
  Future<StackAndShareRun> run({
    required int sessionId,
    required StackAndShareConfig config,
    void Function(StackAndShareProgress progress)? onProgress,
    StackAndShareCancel? cancel,
  });
}

/// The operator's request to stop one Stack & Share run.
class StackAndShareCancel {
  final _requested = Completer<void>();

  bool get isRequested => _requested.isCompleted;

  Future<void> get whenRequested => _requested.future;

  void request() {
    if (!_requested.isCompleted) _requested.complete();
  }
}

/// A finished Stack & Share run: the saved result and, where the run stacked
/// in this process, the integrated and stretched buffers it kept.
class StackAndShareRun {
  const StackAndShareRun({required this.result, this.raw, this.rgba});

  final StackAndShareResult result;
  final StackedRawResult? raw;
  final StackedRgbaResult? rgba;
}

/// Stack & Share on this process's stacker, over this process's database.
class LocalStackAndShareRunner implements StackAndShareRunner {
  LocalStackAndShareRunner({
    required StackAndShareService service,
    required StackLightSelector Function() selector,
  }) : _service = service,
       _selector = selector;

  final StackAndShareService _service;
  final StackLightSelector Function() _selector;

  @override
  Future<StackSelectionCounts> selection({
    required int sessionId,
    required StackAndShareConfig config,
  }) async {
    final summary = await _selector().selectForSession(
      sessionId: sessionId,
      config: config,
    );
    return summary.counts;
  }

  @override
  Future<StackAndShareRun> run({
    required int sessionId,
    required StackAndShareConfig config,
    void Function(StackAndShareProgress progress)? onProgress,
    StackAndShareCancel? cancel,
  }) async {
    final result = await _service.run(
      sessionId: sessionId,
      config: config,
      onProgress: onProgress,
      cancelled: () => cancel?.isRequested == true,
    );
    return StackAndShareRun(
      result: result,
      raw: _service.lastRawResult,
      rgba: _service.lastRgbaResult,
    );
  }
}

/// Stack & Share on a linked client: the host selects and stacks one of its
/// own sessions and keeps the result in its history. The client shows the
/// host's progress and then the saved result; no pixels are stacked here.
class LinkedStackAndShareRunner implements StackAndShareRunner {
  LinkedStackAndShareRunner({
    required HostStackAndShare host,
    required HostLiveStack results,
    required LoggingService logger,
    this.pollInterval = const Duration(seconds: 2),
  }) : _host = host,
       _results = results,
       _logger = logger;

  final HostStackAndShare _host;
  final HostLiveStack _results;
  final LoggingService _logger;

  /// How often the host's job is read when its event stream is quiet.
  final Duration pollInterval;

  @override
  Future<StackSelectionCounts> selection({
    required int sessionId,
    required StackAndShareConfig config,
  }) async {
    try {
      return await _host.stackAndShareSelection(sessionId, config.toWireJson());
    } on ServerError catch (error) {
      if (error.code != noLightsToStackCode) rethrow;
      final details = error.details ?? const <String, dynamic>{};
      const row = 'no lights to stack';
      throw NoLightsToStackException(
        scope: requiredString(details, 'scope', row),
        framesExamined: requiredInt(details, 'framesExamined', row, min: 0),
        lightsExcluded: requiredInt(details, 'lightsExcluded', row, min: 0),
      );
    }
  }

  @override
  Future<StackAndShareRun> run({
    required int sessionId,
    required StackAndShareConfig config,
    void Function(StackAndShareProgress progress)? onProgress,
    StackAndShareCancel? cancel,
  }) async {
    String? jobId;
    var cancelSent = false;
    void sendCancel() {
      final id = jobId;
      if (id == null || cancelSent) return;
      cancelSent = true;
      unawaited(
        _host.cancelJob(id).catchError((Object error) {
          _logger.warning(
            'The host did not take the cancel of Stack & Share job $id: '
            '$error',
            source: 'LinkedStackAndShareRunner',
          );
        }),
      );
    }

    unawaited(cancel?.whenRequested.then((_) => sendCancel()));

    void report(RemoteJob snapshot) {
      jobId ??= snapshot.jobId;
      if (cancel?.isRequested == true) sendCancel();
      final detail = snapshot.progressDetail;
      if (detail == null || onProgress == null) return;
      onProgress(stackAndShareProgressFromWire(detail));
    }

    final job = await _host.stackAndShareRun(
      sessionId,
      config.toWireJson(),
      onUpdate: report,
      pollInterval: pollInterval,
    );
    report(job);
    switch (job.knownState) {
      case JobState.succeeded:
        final done = StackAndShareRunDone.fromJson(
          job.result ?? const <String, dynamic>{},
        );
        final saved = await _results.stackingGetSavedResult(done.resultId);
        return StackAndShareRun(result: saved.result);
      case JobState.cancelled when cancel?.isRequested == true:
        throw const StackAndShareCanceledException();
      case JobState.cancelled:
        throw const StackAndShareHostFailure(
          code: 'job_cancelled',
          message: 'Stack & Share was canceled on the imaging host.',
        );
      case JobState.failed:
      case JobState.queued:
      case JobState.running:
      case null:
        final error = job.error;
        throw StackAndShareHostFailure(
          code: error?['code'] as String?,
          message:
              error?['message'] as String? ??
              'Stack & Share ended ${job.state} on the imaging host.',
        );
    }
  }
}

/// The error code of the host's answer when no light frame of the session
/// qualifies; its details carry [NoLightsToStackException]'s fields.
const noLightsToStackCode = 'no_lights_to_stack';

/// A Stack & Share run the imaging host ended without a result. [code] is the
/// job's error code: a `StackAndShareFailureKind` word for a failure the
/// operator can act on.
class StackAndShareHostFailure implements Exception {
  const StackAndShareHostFailure({required this.code, required this.message});

  final String? code;
  final String message;

  @override
  String toString() => message;
}
