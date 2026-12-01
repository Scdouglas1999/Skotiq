import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_remote_protocol/wire.dart';

import '../job_manager.dart';
import '../response_helpers.dart';
import '../route_table.dart';
import '../validation.dart';
import 'stacking_handlers.dart';

/// Stack & Share for a linked client: the host selects and stacks one of its
/// own sessions and saves the result in its own history, which the client
/// reads through the saved-result routes. The run is a
/// `stacking.stack-and-share` job whose progress detail is the run's
/// [StackAndShareProgress].
class StackAndShareHandlers implements RouteSource {
  @override
  Map<ApiEndpoint, Function> get routes => {
    StackingApi.shareSelection: handleSelection,
    StackingApi.shareRun: handleRun,
  };

  final ProviderContainer container;
  final JobManager jobManager;

  StackAndShareHandlers(this.container, {required this.jobManager});

  StackAndShareRunner get _runner =>
      container.read(stackAndShareRunnerProvider);

  /// POST `/api/stacking/share/selection` — body `{sessionId, config}`.
  /// Answers [StackSelectionCounts]; 422 `no_lights_to_stack` when no light
  /// frame of the session qualifies.
  Future<Response> handleSelection(Request request) async {
    final (sessionId, config) = await _readSessionRequest(request);
    try {
      final counts = await _runner.selection(
        sessionId: sessionId,
        config: config,
      );
      return jsonOk(counts.toJson());
    } on NoLightsToStackException catch (error, stackTrace) {
      throw HandlerFailure(
        code: noLightsToStackCode,
        message: userFacingError(error),
        statusCode: HttpStatus.unprocessableEntity,
        details: {
          'scope': error.scope,
          'framesExamined': error.framesExamined,
          'lightsExcluded': error.lightsExcluded,
        },
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// POST `/api/stacking/share` — body `{sessionId, config}`. Starts the run
  /// as a job; its result is [StackAndShareRunDone]. A failure whose cause the
  /// operator can act on ends the job with that `StackAndShareFailureKind`'s
  /// word as its code.
  Future<Response> handleRun(Request request) async {
    final (sessionId, config) = await _readSessionRequest(request);
    final runner = _runner;
    final job = jobManager.start(
      operation: JobOperation.stackAndShare,
      work: (sink, cancellation) async {
        final cancel = StackAndShareCancel();
        unawaited(cancellation.whenCancelled.then((_) => cancel.request()));
        final StackAndShareRun run;
        try {
          run = await runner.run(
            sessionId: sessionId,
            config: config,
            cancel: cancel,
            onProgress: (progress) => sink.update(
              progress.fraction,
              progress.phase.name,
              detail: _withFileName(progress).toWireJson(),
            ),
          );
        } on StackAndShareCanceledException {
          throw const JobCancelledException('canceled_by_operator');
        } catch (error) {
          throw JobFailedException(
            code:
                stackAndShareFailureKindOf(error)?.wire ??
                'stack_and_share_failed',
            message: userFacingError(error),
          );
        }
        final resultId = run.result.id;
        if (resultId == null) {
          throw const JobFailedException(
            code: 'stack_result_not_saved',
            message: 'The stack finished but its result was not saved.',
          );
        }
        return StackAndShareRunDone(resultId: resultId).toJson();
      },
    );
    return jsonOk({
      'jobId': job.jobId,
      'status': job.state.wireName,
      'operation': job.operation,
    });
  }

  /// The client sees the file being worked on by name; host paths stay here.
  static StackAndShareProgress _withFileName(StackAndShareProgress progress) {
    final file = progress.currentFile;
    return file == null
        ? progress
        : progress.copyWith(currentFile: p.basename(file));
  }

  Future<(int, StackAndShareConfig)> _readSessionRequest(
    Request request,
  ) async {
    final body = await readJsonObject(request);
    final sessionId = requireInt(body, 'sessionId', min: 1);
    final json = requireObject(body, 'config');
    const defaults = StackAndShareConfig.defaults;
    final stacking =
        StackingHandlers.configFromJson(
          optionalObject(json, 'stacking'),
          defaults: defaults.stackingConfig,
        ) ??
        defaults.stackingConfig;
    final sensorWord = optionalString(json, 'sensorMode', maxLength: 16);
    final demosaicWord = optionalString(json, 'demosaicQuality', maxLength: 16);
    final pattern = optionalString(
      json,
      'bayerPatternOverride',
      maxLength: 8,
    )?.toUpperCase();
    if (pattern != null &&
        !const {'RGGB', 'BGGR', 'GRBG', 'GBRG'}.contains(pattern)) {
      throw BadRequestError(
        field: 'bayerPatternOverride',
        expected: 'RGGB, BGGR, GRBG, or GBRG',
      );
    }
    return (
      sessionId,
      StackAndShareConfig(
        stackingConfig: stacking,
        applyCalibration:
            optionalBool(json, 'applyCalibration') ?? defaults.applyCalibration,
        autoStretch: optionalBool(json, 'autoStretch') ?? defaults.autoStretch,
        minQualityScore:
            optionalDouble(json, 'minQualityScore', min: 0) ??
            defaults.minQualityScore,
        rejectUnaccepted:
            optionalBool(json, 'rejectUnaccepted') ?? defaults.rejectUnaccepted,
        sensorMode: sensorWord == null
            ? defaults.sensorMode
            : sensorModeFromWire(sensorWord) ??
                  (throw BadRequestError(
                    field: 'sensorMode',
                    expected: 'mono, osc, or auto',
                  )),
        bayerPatternOverride: pattern,
        demosaicQuality: demosaicWord == null
            ? defaults.demosaicQuality
            : debayerAlgorithmFromWire(demosaicWord) ??
                  (throw BadRequestError(
                    field: 'demosaicQuality',
                    expected: 'bilinear, vng, or superpixel',
                  )),
      ),
    );
  }
}
