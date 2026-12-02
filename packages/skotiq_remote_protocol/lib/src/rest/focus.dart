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
