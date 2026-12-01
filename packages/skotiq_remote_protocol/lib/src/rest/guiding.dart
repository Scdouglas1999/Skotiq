/// Bodies of the `/api/phd2/*` and `/api/guider/*` routes (`GuidingApi`)
/// made of plain numbers and words. The host reads request bodies with its
/// own request validation (a 400 per field); clients encode them here and
/// decode the answers with the `fromJson` readers.
library;

import '../wire/json_fields.dart';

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
}

/// When guiding counts as settled after a start or a dither: within
/// [pixels] for [time] seconds, giving up after [timeout] seconds.
class GuideSettleRequest {
  const GuideSettleRequest({
    required this.pixels,
    required this.time,
    required this.timeout,
  });

  final double pixels;
  final double time;
  final double timeout;

  /// `POST /api/guider/start-guiding`, and the settle half of a dither.
  Map<String, Object?> toJson() => {
    'settlePixels': pixels,
    'settleTime': time,
    'settleTimeout': timeout,
  };
}

/// `POST /api/guider/dither`.
class GuideDitherRequest {
  const GuideDitherRequest({
    required this.amount,
    required this.raOnly,
    required this.settle,
  });

  final double amount;
  final bool raOnly;
  final GuideSettleRequest settle;

  Map<String, Object?> toJson() => {
    'amount': amount,
    'raOnly': raOnly,
    ...settle.toJson(),
  };
}

/// `POST /api/guider/pause`.
class GuidePauseRequest {
  const GuidePauseRequest({required this.paused});

  final bool paused;

  Map<String, Object?> toJson() => {'paused': paused};
}

/// Where PHD2's event server listens: the `POST /api/phd2/connect` body and
/// the query of `GET /api/phd2/running` and `GET /api/phd2/probe`.
class Phd2Endpoint {
  const Phd2Endpoint({required this.host, required this.port});

  final String host;
  final int port;

  Map<String, Object?> toJson() => {'host': host, 'port': port};
}

/// `GET /api/phd2/running`.
class Phd2Running {
  const Phd2Running({required this.running});

  final bool running;

  Map<String, Object?> toJson() => {'running': running};

  factory Phd2Running.fromJson(Map<String, dynamic> json) =>
      Phd2Running(running: requiredBool(json, 'running', 'phd2 running'));
}

/// `POST /api/phd2/clear-calibration`: `ra`, `dec` or `both`.
class Phd2ClearCalibrationRequest {
  const Phd2ClearCalibrationRequest({required this.which});

  final String which;

  Map<String, Object?> toJson() => {'which': which};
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
      names: _names(json, row),
    );
  }

  static List<String> _names(Map<String, dynamic> json, String row) {
    final value = json['names'];
    if (value is! List) {
      throw FormatException('$row.names must be a string array');
    }
    return [
      for (var index = 0; index < value.length; index++)
        value[index] is String
            ? value[index] as String
            : throw FormatException('$row.names[$index] must be a string'),
    ];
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
}
