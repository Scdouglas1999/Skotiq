import '../wire/wire_time.dart';

/// The live-view protocol, spoken on [WebSocketApi.liveView] and on the WebRTC
/// data channel [liveViewDataChannelLabel]. Text frames are JSON; each
/// [LiveViewFrameMeta] is followed by one binary frame holding that frame's
/// JPEG bytes.
///
/// Client to host: [LiveViewSubscribe] (begins or replaces the socket's
/// subscription), [LiveViewFrameType.unsubscribe] (stops it; the socket stays
/// open), [LiveViewFrameType.ping]. Host to client: [LiveViewReady] once per
/// accepted subscribe, [LiveViewFrameMeta] per frame, [LiveViewError] (the
/// socket stays open), [LiveViewStopped], and a pong per ping.
enum LiveViewFrameType {
  subscribe('subscribe'),
  unsubscribe('unsubscribe'),
  ping('ping'),
  pong('pong'),
  ready('ready'),
  frameMeta('frame_meta'),
  error('error'),
  stopped('stopped');

  const LiveViewFrameType(this.word);

  final String word;

  /// The type [frame] names; null for a word this build does not know.
  static LiveViewFrameType? of(Map<String, Object?> frame) {
    final word = frame['type'];
    for (final type in values) {
      if (type.word == word) return type;
    }
    return null;
  }

  /// A frame of this type with no fields (`unsubscribe`, `ping`).
  Map<String, Object?> toJson() => {'type': word};
}

/// The label of the WebRTC data channel that carries live view. The host opens
/// it; the client accepts only a channel with this label.
const String liveViewDataChannelLabel = 'live-view-frames';

/// The stream settings a subscriber gets for every field it leaves out.
abstract final class LiveViewDefaults {
  static const int maxDim = 1024;
  static const double maxFps = 2.0;
  static const int jpegQuality = 70;
}

/// A crop in the host's full-size frame, in that frame's pixels, so a client
/// can zoom without downloading the whole frame first.
class LiveViewRegion {
  final int x;
  final int y;
  final int width;
  final int height;

  const LiveViewRegion({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  Map<String, Object?> toJson() => {'x': x, 'y': y, 'w': width, 'h': height};

  factory LiveViewRegion.fromJson(Map<String, Object?> json) {
    final x = (json['x'] as num?)?.toInt() ?? 0;
    final y = (json['y'] as num?)?.toInt() ?? 0;
    final w = (json['w'] as num?)?.toInt() ?? 0;
    final h = (json['h'] as num?)?.toInt() ?? 0;
    if (w <= 0 || h <= 0) {
      throw FormatException('LiveViewRegion w/h must be positive: w=$w h=$h');
    }
    return LiveViewRegion(x: x, y: y, width: w, height: h);
  }
}

/// Why the host refused a live-view request or could not send a frame.
enum LiveViewErrorCode {
  badMessage('bad_message'),
  unknownType('unknown_type'),
  badSubscribe('bad_subscribe'),
  badRegion('bad_region'),
  captureFailed('capture_failed'),
  liveViewUnavailable('live_view_unavailable'),
  decodeFailed('decode_failed');

  const LiveViewErrorCode(this.word);

  final String word;
}

/// A client request the host refuses, with the code its [LiveViewError] names.
final class LiveViewRequestError implements Exception {
  const LiveViewRequestError(this.code, this.message);

  final LiveViewErrorCode code;
  final String message;

  LiveViewError toFrame() => LiveViewError(code: code.word, message: message);

  @override
  String toString() => 'LiveViewRequestError(${code.word}: $message)';
}

/// A subscribe request. A setting left null takes the host's default
/// ([LiveViewDefaults]); the host clamps what it is given.
final class LiveViewSubscribe {
  const LiveViewSubscribe({
    required this.deviceId,
    this.maxDim,
    this.maxFps,
    this.jpegQuality,
    this.region,
  });

  /// Throws [LiveViewRequestError] for a request without a device id
  /// ([LiveViewErrorCode.badSubscribe]) or with a region that is no region
  /// ([LiveViewErrorCode.badRegion]). A setting that is not a number reads as
  /// left out.
  factory LiveViewSubscribe.fromJson(Map<String, Object?> json) {
    final deviceId = json['deviceId'];
    if (deviceId is! String || deviceId.isEmpty) {
      throw const LiveViewRequestError(
        LiveViewErrorCode.badSubscribe,
        'subscribe requires non-empty string `deviceId`',
      );
    }
    LiveViewRegion? region;
    final regionRaw = json['region'];
    if (regionRaw is Map) {
      try {
        region = LiveViewRegion.fromJson(
          regionRaw.map((k, v) => MapEntry(k.toString(), v as Object?)),
        );
      } on FormatException catch (e) {
        throw LiveViewRequestError(LiveViewErrorCode.badRegion, e.message);
      }
    }
    final maxDim = json['maxDim'];
    final maxFps = json['maxFps'];
    final jpegQuality = json['jpegQuality'];
    return LiveViewSubscribe(
      deviceId: deviceId,
      maxDim: maxDim is num ? maxDim.toInt() : null,
      maxFps: maxFps is num ? maxFps.toDouble() : null,
      jpegQuality: jpegQuality is num ? jpegQuality.toInt() : null,
      region: region,
    );
  }

  final String deviceId;
  final int? maxDim;
  final double? maxFps;
  final int? jpegQuality;
  final LiveViewRegion? region;

  Map<String, Object?> toJson() => {
    'type': LiveViewFrameType.subscribe.word,
    'deviceId': deviceId,
    'maxDim': ?maxDim,
    'maxFps': ?maxFps,
    'jpegQuality': ?jpegQuality,
    if (region != null) 'region': region!.toJson(),
  };
}

/// The host's acceptance of a subscribe, with the settings it will stream at.
final class LiveViewReady {
  const LiveViewReady({
    required this.deviceId,
    required this.maxDim,
    required this.maxFps,
    required this.jpegQuality,
    this.region,
  });

  final String deviceId;
  final int maxDim;
  final double maxFps;
  final int jpegQuality;
  final LiveViewRegion? region;

  Map<String, Object?> toJson() => {
    'type': LiveViewFrameType.ready.word,
    'deviceId': deviceId,
    'maxDim': maxDim,
    'maxFps': maxFps,
    'jpegQuality': jpegQuality,
    if (region != null) 'region': region!.toJson(),
  };
}

/// What the next binary frame holds. [frameNumber] counts from 1 per
/// subscription, so a gap is a dropped frame.
final class LiveViewFrameMeta {
  const LiveViewFrameMeta({
    required this.deviceId,
    required this.width,
    required this.height,
    required this.frameNumber,
    required this.serverTimestamp,
  });

  /// Throws [FormatException] for a frame without a device id or a size: the
  /// JPEG that follows could not be shown.
  factory LiveViewFrameMeta.fromJson(Map<String, Object?> json) {
    final deviceId = json['deviceId'];
    if (deviceId is! String || deviceId.isEmpty) {
      throw const FormatException('LiveViewFrame metadata missing deviceId');
    }
    final width = json['width'];
    final height = json['height'];
    if (width is! int || height is! int || width <= 0 || height <= 0) {
      throw FormatException(
        'LiveViewFrame metadata width/height invalid: '
        'width=$width height=$height',
      );
    }
    final frameNumber = json['frameNumber'];
    final timestamp = json['serverTimestamp'];
    return LiveViewFrameMeta(
      deviceId: deviceId,
      width: width,
      height: height,
      frameNumber: frameNumber is int ? frameNumber : 0,
      serverTimestamp:
          (timestamp is String
              ? tryParseInstant(timestamp, offsetless: Offsetless.local)
              : null) ??
          DateTime.now().toUtc(),
    );
  }

  final String deviceId;
  final int width;
  final int height;
  final int frameNumber;
  final DateTime serverTimestamp;

  Map<String, Object?> toJson() => {
    'type': LiveViewFrameType.frameMeta.word,
    'deviceId': deviceId,
    'width': width,
    'height': height,
    'frameNumber': frameNumber,
    'serverTimestamp': serverTimestamp.toWireTime(),
  };
}

/// A refused request or a frame the host could not send; [code] is a
/// [LiveViewErrorCode] word. The socket stays open.
final class LiveViewError {
  const LiveViewError({
    required this.code,
    required this.message,
    this.deviceId,
  });

  /// A frame without a message reads as one naming its code.
  factory LiveViewError.fromJson(Map<String, Object?> json) {
    final code = json['code'];
    final message = json['message'];
    final deviceId = json['deviceId'];
    return LiveViewError(
      code: code is String ? code : '',
      message: message is String ? message : 'live-view error: $code',
      deviceId: deviceId is String ? deviceId : null,
    );
  }

  final String code;
  final String message;
  final String? deviceId;

  Map<String, Object?> toJson() => {
    'type': LiveViewFrameType.error.word,
    'code': code,
    'deviceId': ?deviceId,
    'message': message,
  };
}

/// Why the host ended a subscription.
enum LiveViewStopReason {
  unsubscribed('unsubscribed'),
  serverShutdown('server_shutdown');

  const LiveViewStopReason(this.word);

  final String word;
}

/// The host ended the subscription; a server shutdown closes the socket next.
final class LiveViewStopped {
  const LiveViewStopped(this.reason);

  final LiveViewStopReason reason;

  Map<String, Object?> toJson() => {
    'type': LiveViewFrameType.stopped.word,
    'reason': reason.word,
  };
}

/// The host's answer to a ping.
Map<String, Object?> liveViewPong(DateTime at) => {
  'type': LiveViewFrameType.pong.word,
  'timestamp': at.toWireTime(),
};
