/// Plain request bodies of the focus-model routes.
library;

import 'request_body.dart';

/// `FocusModelApi.clearPredictiveSamples`: clearing the predictive-focus
/// samples of [filter].
class FocusSamplesClearRequest {
  const FocusSamplesClearRequest({required this.filter});

  final String filter;

  Map<String, Object?> toJson() => {'filter': filter};

  factory FocusSamplesClearRequest.fromBody(RequestBody body) =>
      FocusSamplesClearRequest(
        filter: body.requireString('filter', maxLength: 128),
      );
}

/// `POST /api/focus-model/add-point`: one focus measurement at [temperature]
/// degrees C: the focuser [position] and the star [hfr] there.
/// Bounds: ambient limits well outside any observatory, a focuser position
/// cannot be negative, and HFR is a radius in pixels.
class FocusPointRequest {
  const FocusPointRequest({
    required this.temperature,
    required this.position,
    required this.hfr,
    this.filter,
  });

  final double temperature;
  final int position;
  final double hfr;
  final String? filter;

  Map<String, Object?> toJson() => {
    'temperature': temperature,
    'position': position,
    'hfr': hfr,
    'filter': ?filter,
  };

  factory FocusPointRequest.fromBody(RequestBody body) => FocusPointRequest(
    temperature: body.requireDouble('temperature', min: -100, max: 100),
    position: body.requireInt('position', min: 0),
    hfr: body.requireDouble('hfr', min: 0, max: 1000),
    filter: body.optionalString('filter'),
  );
}

/// `FocusModelApi.updatePredictiveConfig`: the whole predictive-autofocus
/// configuration. The low-confidence threshold must not exceed the high one.
class PredictiveAfConfigUpdate {
  const PredictiveAfConfigUpdate({
    required this.enabled,
    required this.minSamplesForTrust,
    required this.highConfidenceThreshold,
    required this.lowConfidenceThreshold,
    required this.minCorrectionFactor,
    required this.driftThresholdSteps,
    required this.driftRunsBeforeWarn,
  });

  final bool enabled;
  final int minSamplesForTrust;
  final double highConfidenceThreshold;
  final double lowConfidenceThreshold;
  final double minCorrectionFactor;
  final int driftThresholdSteps;
  final int driftRunsBeforeWarn;

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'minSamplesForTrust': minSamplesForTrust,
    'highConfidenceThreshold': highConfidenceThreshold,
    'lowConfidenceThreshold': lowConfidenceThreshold,
    'minCorrectionFactor': minCorrectionFactor,
    'driftThresholdSteps': driftThresholdSteps,
    'driftRunsBeforeWarn': driftRunsBeforeWarn,
  };

  factory PredictiveAfConfigUpdate.fromBody(RequestBody body) {
    final high = body.requireDouble(
      'highConfidenceThreshold',
      min: 0.5,
      max: 1,
    );
    final low = body.requireDouble('lowConfidenceThreshold', min: 0, max: 0.9);
    if (low > high) {
      throw BadRequestError(
        field: 'lowConfidenceThreshold',
        expected: 'number_lte_high_threshold',
        message: 'Low-confidence threshold must not exceed the high threshold',
      );
    }
    return PredictiveAfConfigUpdate(
      enabled: body.requireBool('enabled'),
      minSamplesForTrust: body.requireInt(
        'minSamplesForTrust',
        min: 3,
        max: 50,
      ),
      highConfidenceThreshold: high,
      lowConfidenceThreshold: low,
      minCorrectionFactor: body.requireDouble(
        'minCorrectionFactor',
        min: 0,
        max: 1,
      ),
      driftThresholdSteps: body.requireInt(
        'driftThresholdSteps',
        min: 20,
        max: 2000,
      ),
      driftRunsBeforeWarn: body.requireInt(
        'driftRunsBeforeWarn',
        min: 1,
        max: 20,
      ),
    );
  }
}
