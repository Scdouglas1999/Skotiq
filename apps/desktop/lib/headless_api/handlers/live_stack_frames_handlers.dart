import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_remote_protocol/wire.dart';

import '../job_manager.dart';
import '../response_helpers.dart';
import '../route_table.dart';
import '../validation.dart';

/// Frames already on this host's disk that a linked client asks it to add to
/// the running live stack, such as tonight's frames behind a new reference.
/// The host's own stack adds them ([LiveStackingNotifier.addFrames]), so the
/// client sees the stack grow through the host's runtime channel and fetches
/// the pixels once per new revision instead of once per frame.
class LiveStackFramesHandlers implements RouteSource {
  @override
  Map<ApiEndpoint, Function> get routes => {
    StackingApi.addFrames: handleAddFrames,
  };

  final ProviderContainer container;
  final JobManager jobManager;

  LiveStackFramesHandlers(this.container, {required this.jobManager});

  static const _maxFrames = 5000;

  /// POST `/api/stacking/frames` — body [LiveStackFramesRequest]. A
  /// `stacking.add-frames` job whose result is [LiveStackFramesDone]; 409
  /// `no_active_stack` before the stack has a reference, 409
  /// `frames_already_adding` while an earlier batch is still being added.
  Future<Response> handleAddFrames(Request request) async {
    final body = await readJsonObject(request);
    final raw = body['imagePaths'];
    if (raw is! List || raw.isEmpty || raw.length > _maxFrames) {
      throw BadRequestError(
        field: 'imagePaths',
        expected: 'array of 1 to $_maxFrames host paths',
      );
    }
    final paths = <String>[
      for (final path in raw)
        if (path is String && path.trim().isNotEmpty && path.length <= 4096)
          path.trim()
        else
          throw BadRequestError(
            field: 'imagePaths',
            expected: 'non-empty host paths of at most 4096 characters',
          ),
    ];
    final state = container.read(liveStackingProvider);
    if (state.status != LiveStackingStatus.running ||
        state.filterStacks.isEmpty) {
      return jsonError(
        code: 'no_active_stack',
        message: 'Live stacking has no reference frame to add frames to.',
        statusCode: 409,
      );
    }
    final adding = jobManager.list(
      operation: JobOperation.liveStackAddFrames.wire,
    );
    if (adding.any((job) => !job.state.isTerminal)) {
      return jsonError(
        code: 'frames_already_adding',
        message: 'The live stack is still adding the frames it was sent.',
        statusCode: 409,
      );
    }
    final stack = container.read(liveStackingProvider.notifier);
    final job = jobManager.start(
      operation: JobOperation.liveStackAddFrames,
      work: (sink, cancellation) async {
        final total = paths.length;
        sink.update(0, 'Adding $total frames');
        final added = await stack.addFrames(
          paths,
          onFrame: (done) => sink.update(done / total, 'Frame $done of $total'),
          cancelled: () => cancellation.isCancelled,
        );
        return LiveStackFramesDone(
          framesAdded: added,
          framesTotal: total,
        ).toJson();
      },
    );
    return jsonOk({
      'jobId': job.jobId,
      'status': job.state.wireName,
      'operation': job.operation,
    });
  }
}
