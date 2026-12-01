import 'package:skotiq_remote_protocol/wire_models.dart'
    show StackSelectionCounts;

import '../models/imaging/stack_and_share_models.dart';
import 'stack_and_share_service.dart';
import 'stack_light_selector.dart';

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
  /// phase and frame to [onProgress].
  Future<StackAndShareRun> run({
    required int sessionId,
    required StackAndShareConfig config,
    void Function(StackAndShareProgress progress)? onProgress,
  });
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
  }) async {
    final result = await _service.run(
      sessionId: sessionId,
      config: config,
      onProgress: onProgress,
    );
    return StackAndShareRun(
      result: result,
      raw: _service.lastRawResult,
      rgba: _service.lastRgbaResult,
    );
  }
}

/// Stack & Share on a linked client.
class LinkedStackAndShareRunner implements StackAndShareRunner {
  const LinkedStackAndShareRunner();

  static const _refusal =
      'Stack & Share runs on the imaging host. Open Skotiq on that computer '
      'to stack a completed session.';

  @override
  Future<StackSelectionCounts> selection({
    required int sessionId,
    required StackAndShareConfig config,
  }) => throw StateError(_refusal);

  @override
  Future<StackAndShareRun> run({
    required int sessionId,
    required StackAndShareConfig config,
    void Function(StackAndShareProgress progress)? onProgress,
  }) => throw StateError(_refusal);
}
