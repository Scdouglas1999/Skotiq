import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:shelf/shelf.dart';

import '../response_helpers.dart';
import '../validation.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import '../route_table.dart';
import 'package:skotiq_core/utils.dart';
import '../display_buffer_jpeg.dart';
import '../allowed_roots.dart';

part 'flat_wizard_run_handlers.dart';

class FlatWizardHandlers implements RouteSource {
  @override
  Map<ApiEndpoint, Function> get routes => {
    FlatWizardApi.run: handleStartRun,
    FlatWizardApi.cancelRun: handleCancelRun,
    FlatWizardApi.runState: handleGetRunState,
    FlatWizardApi.preview: handleGetPreview,
    FlatWizardApi.calibrateFilter: handleCalibrateFilter,
    FlatWizardApi.calibrateMultipleFilters: handleCalibrateMultipleFilters,
    FlatWizardApi.generateSequence: handleGenerateSequence,
    FlatWizardApi.quickCalibrate: handleQuickCalibrate,
  };

  final ProviderContainer container;

  FlatWizardHandlers(this.container);

  LoggingService get _logger => container.read(loggingServiceProvider);

  void _logInfo(String message) =>
      _logger.info(message, source: 'FlatWizardHandlers');

  Future<Response> handleCalibrateFilter(Request request) async {
    _logInfo('[API] POST /api/flat-wizard/calibrate');
    // Every value is checked (a 400) before the service, and so the camera,
    // is touched.
    final FlatCalibrateRequest(
      :deviceId,
      :filter,
      :targetAdu,
      :tolerance,
      :minExposure,
      :maxExposure,
      :maxIterations,
      :capture,
    ) = await readBody(
      request,
      FlatCalibrateRequest.fromBody,
    );
    final (gain, offset) = _resolveGainOffset(capture);

    final service = container.read(flatWizardServiceProvider);
    final result = await service.calibrateFilter(
      deviceId: deviceId,
      filter: filter,
      targetAdu: targetAdu,
      tolerance: tolerance,
      minExposure: minExposure,
      maxExposure: maxExposure,
      maxIterations: maxIterations,
      binX: capture.binX,
      binY: capture.binY,
      gain: gain,
      offset: offset,
    );

    return jsonOk({'result': _flatResultToJson(result)});
  }

  Future<Response> handleCalibrateMultipleFilters(Request request) async {
    _logInfo('[API] POST /api/flat-wizard/calibrate-multi');
    final FlatCalibrateMultiRequest(
      :deviceId,
      :filters,
      :targetAdu,
      :tolerance,
      :minExposure,
      :maxExposure,
      :maxIterations,
      :capture,
    ) = await readBody(
      request,
      FlatCalibrateMultiRequest.fromBody,
    );
    final (gain, offset) = _resolveGainOffset(capture);

    final service = container.read(flatWizardServiceProvider);
    final results = await service.calibrateMultipleFilters(
      deviceId: deviceId,
      filters: filters,
      targetAdu: targetAdu,
      tolerance: tolerance,
      minExposure: minExposure,
      maxExposure: maxExposure,
      maxIterations: maxIterations,
      binX: capture.binX,
      binY: capture.binY,
      gain: gain,
      offset: offset,
    );

    return jsonOk({
      'results': results.map((r) => _flatResultToJson(r)).toList(),
    });
  }

  Future<Response> handleGenerateSequence(Request request) async {
    _logInfo('[API] POST /api/flat-wizard/generate-sequence');
    final FlatSequenceRequest(
      :calibrations,
      :framesPerFilter,
      :sequenceName,
      :description,
      :binX,
      :binY,
      :gain,
      :offset,
      :onlySuccessful,
    ) = await readBody(
      request,
      FlatSequenceRequest.fromBody,
    );

    final service = container.read(flatWizardServiceProvider);
    final sequence = service.generateCompleteSequence(
      calibrations: [
        for (final c in calibrations)
          FlatResult(
            filter: c.filter,
            exposure: c.exposure,
            adu: c.adu,
            success: c.success,
            iterations: c.iterations,
            errorMessage: c.errorMessage,
          ),
      ],
      framesPerFilter: framesPerFilter,
      sequenceName: sequenceName,
      description: description,
      binX: binX,
      binY: binY,
      gain: gain,
      offset: offset,
      onlySuccessful: onlySuccessful,
    );

    return jsonOk({'sequence': _sequenceToJson(sequence)});
  }

  Future<Response> handleQuickCalibrate(Request request) async {
    _logInfo('[API] POST /api/flat-wizard/quick-calibrate');
    final FlatQuickCalibrateRequest(
      :deviceId,
      :filter,
      :targetAdu,
      :tolerancePercent,
      :capture,
    ) = await readBody(
      request,
      FlatQuickCalibrateRequest.fromBody,
    );
    final (gain, offset) = _resolveGainOffset(capture);

    final service = container.read(flatWizardServiceProvider);
    final result = await service.quickCalibrate(
      deviceId: deviceId,
      filter: filter,
      targetAdu: targetAdu,
      tolerancePercent: tolerancePercent,
      binX: capture.binX,
      binY: capture.binY,
      gain: gain,
      offset: offset,
    );

    return jsonOk({'result': _flatResultToJson(result)});
  }

  /// The request's gain and offset, each falling back to the active
  /// equipment profile's default. A request value is never negative, so a
  /// negative one can only be the profile's.
  (int, int) _resolveGainOffset(FlatCaptureFields capture) {
    final FlatCaptureFields(:gain, :offset) = capture;

    int resolvedGain;
    int resolvedOffset;
    if (gain != null && offset != null) {
      resolvedGain = gain;
      resolvedOffset = offset;
    } else {
      final profile = container.read(activeEquipmentProfileProvider);
      final fallbackGain = gain ?? profile?.defaultGain;
      final fallbackOffset = offset ?? profile?.defaultOffset;
      if (fallbackGain == null || fallbackOffset == null) {
        throw BadRequestError(
          field: gain == null ? 'gain' : 'offset',
          expected: 'integer',
          message:
              'Flat calibration requires gain and offset, either in the request or on the active equipment profile.',
        );
      }
      resolvedGain = fallbackGain;
      resolvedOffset = fallbackOffset;
    }

    // Validate the FINAL resolved pair, not just the client input. A negative
    // value here can only have come from a stored profile default, which is host
    // misconfiguration rather than a malformed request — fail closed with a 500
    // (a HandlerFailure, the repo's structured host-side failure) so the bad
    // value can never reach the camera, and is never coerced to zero.
    if (resolvedGain < 0 || resolvedOffset < 0) {
      throw HandlerFailure(
        code: 'invalid_profile_gain_offset',
        statusCode: 500,
        message:
            'The active equipment profile has a negative default gain or '
            'offset; fix the profile before running flat calibration.',
      );
    }

    return (resolvedGain, resolvedOffset);
  }

  Map<String, dynamic> _flatResultToJson(FlatResult result) {
    return {
      'filter': result.filter,
      'exposure': result.exposure,
      'adu': result.adu,
      'success': result.success,
      'iterations': result.iterations,
      'errorMessage': result.errorMessage,
    };
  }

  Map<String, dynamic> _sequenceToJson(Sequence sequence) {
    return {
      'id': sequence.id,
      'name': sequence.name,
      'description': sequence.description,
      'rootNodeId': sequence.rootNodeId,
      'isTemplate': sequence.isTemplate,
      'createdAt': sequence.createdAt.millisecondsSinceEpoch,
      'modifiedAt': sequence.modifiedAt.millisecondsSinceEpoch,
      'nodes': sequence.nodes.map(
        (key, node) => MapEntry(key, _nodeToJson(node)),
      ),
    };
  }

  Map<String, dynamic> _nodeToJson(SequenceNode node) {
    final base = {
      'id': node.id,
      'name': node.name,
      'type': node.runtimeType.toString(),
      'parentId': node.parentId,
      'orderIndex': node.orderIndex,
      'isEnabled': node.isEnabled,
    };

    if (node is ExposureNode) {
      base['durationSecs'] = node.durationSecs;
      base['count'] = node.count;
      base['filter'] = node.filter;
      base['gain'] = node.gain;
      base['offset'] = node.offset;
      base['binning'] = node.binning.name;
      base['frameType'] = node.frameType.name;
    } else if (node is InstructionSetNode) {
      base['childIds'] = node.childIds;
    }

    return base;
  }
}
