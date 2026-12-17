/// Bodies of the `/api/phd2/*` and `/api/guider/*` routes (`GuidingApi`)
/// made of plain numbers and words. The host reads request bodies with its
/// own request validation (a 400 per field); clients encode them here and
/// decode the answers with the `fromJson` readers.
library;

import '../wire/json_fields.dart';
import 'request_body.dart';

/// A guide-camera pixel: `POST /api/guider/find-star` and
/// `GET /api/guider/lock-position` answer one.
class GuidePixel {
  const GuidePixel(this.x, this.y);

  final double x;
  final double y;

  Map<String, Object?> toJson() => {'x': x, 'y': y};

  factory GuidePixel.fromJson(Map<String, dynamic> json) {
    const row = 'guide pixel';
    return GuidePixel(
      requiredDouble(json, 'x', row),
      requiredDouble(json, 'y', row),
    );
  }
}

/// `POST /api/guider/set-lock-position`. [exact] false lets the guider move
/// the lock onto the nearest star.
class GuideLockRequest {
  const GuideLockRequest({
    required this.x,
    required this.y,
    required this.exact,
  });

  final double x;
  final double y;
  final bool exact;

  Map<String, Object?> toJson() => {'x': x, 'y': y, 'exact': exact};

  factory GuideLockRequest.fromBody(RequestBody body) => GuideLockRequest(
    x: body.requireDouble('x'),
    y: body.requireDouble('y'),
    exact: body.optionalBool('exact') ?? false,
  );
}

/// When guiding counts as settled after a start or a dither: within
/// [pixels] for [time] seconds, giving up after [timeout] seconds. A value
/// left out is the host's saved one.
class GuideSettleRequest {
  const GuideSettleRequest({this.pixels, this.time, this.timeout});

  final double? pixels;
  final double? time;
  final double? timeout;

  /// `POST /api/guider/start-guiding`, and the settle half of a dither.
  Map<String, Object?> toJson() => {
    'settlePixels': ?pixels,
    'settleTime': ?time,
    'settleTimeout': ?timeout,
  };

  factory GuideSettleRequest.fromBody(RequestBody body) {
    final pixels = body.optionalDouble('settlePixels');
    final time = body.optionalDouble('settleTime');
    final timeout = body.optionalDouble('settleTimeout');
    if (pixels != null) checkPixels(pixels);
    if (time != null) checkTime(time);
    if (timeout != null) checkTimeout(timeout);
    return GuideSettleRequest(pixels: pixels, time: time, timeout: timeout);
  }

  static void checkPixels(double pixels) {
    if (!pixels.isFinite || pixels < 0.05 || pixels > 20) {
      throw BadRequestError(
        field: 'settlePixels',
        expected: 'finite number from 0.05 to 20',
      );
    }
  }

  static void checkTime(double time) {
    if (!time.isFinite || time < 0 || time > 120) {
      throw BadRequestError(
        field: 'settleTime',
        expected: 'finite number from 0 to 120',
      );
    }
  }

  static void checkTimeout(double timeout) {
    if (!timeout.isFinite || timeout < 1 || timeout > 600) {
      throw BadRequestError(
        field: 'settleTimeout',
        expected: 'finite number from 1 to 600',
      );
    }
  }
}

/// `POST /api/guider/dither`.
class GuideDitherRequest {
  const GuideDitherRequest({this.amount, this.raOnly, required this.settle});

  /// Pixels; the host's saved amount when null.
  final double? amount;

  /// The host's saved choice when null.
  final bool? raOnly;
  final GuideSettleRequest settle;

  Map<String, Object?> toJson() => {
    'amount': ?amount,
    'raOnly': ?raOnly,
    ...settle.toJson(),
  };

  factory GuideDitherRequest.fromBody(RequestBody body) {
    final amount = body.optionalDouble('amount');
    if (amount != null) checkAmount(amount);
    final settle = GuideSettleRequest.fromBody(body);
    return GuideDitherRequest(
      amount: amount,
      settle: settle,
      raOnly: body.optionalBool('raOnly'),
    );
  }

  static void checkAmount(double amount) {
    if (!amount.isFinite || amount < 0.1 || amount > 100) {
      throw BadRequestError(
        field: 'amount',
        expected: 'finite number from 0.1 to 100',
      );
    }
  }
}

/// `POST /api/guider/pause`.
class GuidePauseRequest {
  const GuidePauseRequest({required this.paused});

  final bool paused;

  Map<String, Object?> toJson() => {'paused': paused};

  factory GuidePauseRequest.fromBody(RequestBody body) =>
      GuidePauseRequest(paused: body.requireBool('paused'));
}

/// Where PHD2's event server listens: the `POST /api/phd2/connect` body and
/// the query of `GET /api/phd2/running` and `GET /api/phd2/probe`.
class Phd2Endpoint {
  const Phd2Endpoint({required this.host, required this.port});

  final String host;
  final int port;

  Map<String, Object?> toJson() => {'host': host, 'port': port};

  /// The connect body; PHD2's default endpoint when left out.
  factory Phd2Endpoint.fromBody(RequestBody body) => Phd2Endpoint(
    host: body.optionalString('host', maxLength: 253) ?? 'localhost',
    port: body.optionalInt('port', min: 1, max: 65535) ?? 4400,
  );
}

/// `GET /api/phd2/running`.
class Phd2Running {
  const Phd2Running({required this.running});

  final bool running;

  Map<String, Object?> toJson() => {'running': running};

  factory Phd2Running.fromJson(Map<String, dynamic> json) =>
      Phd2Running(running: requiredBool(json, 'running', 'phd2 running'));
}

/// `POST /api/phd2/clear-calibration`: PHD2's `mount`, `ao` (adaptive
/// optics) or `both`.
class Phd2ClearCalibrationRequest {
  const Phd2ClearCalibrationRequest({required this.which});

  final String which;

  Map<String, Object?> toJson() => {'which': which};

  factory Phd2ClearCalibrationRequest.fromBody(RequestBody body) =>
      Phd2ClearCalibrationRequest(
        which: body.optionalString('which') ?? 'both',
      );
}

/// `GET /api/phd2/algo-params?axis=`.
class Phd2AlgoParamNames {
  const Phd2AlgoParamNames({required this.axis, required this.names});

  final String axis;
  final List<String> names;

  Map<String, Object?> toJson() => {'axis': axis, 'names': names};

  factory Phd2AlgoParamNames.fromJson(Map<String, dynamic> json) {
    const row = 'phd2 algo param names';
    return Phd2AlgoParamNames(
      axis: requiredString(json, 'axis', row),
      names: [...requiredStringList(json, 'names', row, allowEmpty: true)],
    );
  }
}

/// One PHD2 guide-algorithm parameter: the `GET /api/phd2/algo-param`
/// answer and the `POST /api/phd2/algo-param` body.
class Phd2AlgoParamValue {
  const Phd2AlgoParamValue({
    required this.axis,
    required this.name,
    required this.value,
  });

  final String axis;
  final String name;
  final double value;

  Map<String, Object?> toJson() => {'axis': axis, 'name': name, 'value': value};

  factory Phd2AlgoParamValue.fromJson(Map<String, dynamic> json) {
    const row = 'phd2 algo param';
    return Phd2AlgoParamValue(
      axis: requiredString(json, 'axis', row),
      name: requiredString(json, 'name', row),
      value: requiredDouble(json, 'value', row),
    );
  }

  /// The `POST /api/phd2/algo-param` body.
  factory Phd2AlgoParamValue.fromBody(RequestBody body) {
    final axis = body.requireString('axis');
    if (axis != 'ra' && axis != 'dec') {
      throw BadRequestError(field: 'axis', expected: "'ra' or 'dec'");
    }
    return Phd2AlgoParamValue(
      axis: axis,
      name: body.requireString('name'),
      value: body.requireDouble('value'),
    );
  }
}
