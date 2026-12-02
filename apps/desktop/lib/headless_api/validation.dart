import 'dart:convert';

// bridge-boundary: headless_validation
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge_error;
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/errors.dart' show bridgeErrorSentence;

import 'package:skotiq_remote_protocol/wire.dart';

import 'response_helpers.dart';

/// Operator-readable sentence for an arbitrary thrown object, for handlers
/// that build their own error body instead of letting the host's error
/// translation (`errorTranslationMiddleware`) do it.
///
/// `$e` on a bridge error is its debug form, and remote clients
/// render `message` verbatim — so any handler interpolating a caught backend
/// error into a user-facing string must route it through here.
String describeBackendError(Object error) =>
    error is bridge_error.SkotiqError ? _sentence(error) : error.toString();

/// What the host answers a flutter_rust_bridge [bridge_error.SkotiqError]
/// with: the HTTP status, the wire code, the operator-readable sentence and
/// the body layout.
final class BackendErrorReply {
  const BackendErrorReply({
    required this.statusCode,
    required this.code,
    required this.message,
    required this.layout,
    required this.carriesRequestId,
    required this.isRefusal,
  });

  final int statusCode;
  final String code;
  final String message;
  final ApiErrorLayout layout;
  final bool carriesRequestId;

  /// A state of the rig the caller can act on, with a code of its own.
  final bool isRefusal;

  Map<String, Object?> body(String requestId) {
    final json = ApiErrorBody(
      code: code,
      message: message,
      layout: layout,
      requestId: carriesRequestId ? requestId : null,
    ).toJson();
    if (carriesRequestId && layout != ApiErrorLayout.codeAsError) {
      json['requestId'] = requestId;
    }
    return json;
  }

  Response response(String requestId) =>
      jsonResponse(body(requestId), statusCode: statusCode);
}

/// The reply for [error] when it is a bridge error, else null.
BackendErrorReply? backendErrorReply(Object error) =>
    error is bridge_error.SkotiqError ? _backendErrorReply(error) : null;

/// The status lets a remote tablet react ("not supported", "not connected",
/// "bad request") instead of an opaque 500; genuinely internal or driver
/// faults stay 500. The sentence is the one core's error table gives
/// ([bridgeErrorSentence]), not the error's debug `toString()`.
///
/// An EXHAUSTIVE switch over the kind: a kind added to the bridge stops this
/// function compiling instead of silently falling to a 500. Do not
/// reintroduce a catch-all.
///
/// An exposure the camera delivered but validation rejected (saturated,
/// all-zero, wrong pixel count) is 422: the request was well-formed and the
/// driver worked, so it is not an internal fault, and a retry-on-5xx client
/// must not retry a request that cannot succeed until the exposure changes.
///
/// A refusal is an ordinary state of the rig the caller can act on, answered
/// with its own code. Each guider and DepthLock refusal comes from one route
/// only, which keeps the body that route has always written.
BackendErrorReply _backendErrorReply(bridge_error.SkotiqError e) {
  BackendErrorReply refusal(
    int statusCode,
    String code, {
    String? message,
    ApiErrorLayout layout = ApiErrorLayout.codeAsError,
    bool carriesRequestId = true,
  }) => BackendErrorReply(
    statusCode: statusCode,
    code: code,
    message: message ?? _sentence(e),
    layout: layout,
    carriesRequestId: carriesRequestId,
    isRefusal: true,
  );

  BackendErrorReply plain(int statusCode) => BackendErrorReply(
    statusCode: statusCode,
    code: backendErrorCode(statusCode),
    message: _sentence(e),
    layout: ApiErrorLayout.errorAsCode,
    carriesRequestId: true,
    isRefusal: false,
  );

  return switch (e.kind) {
    bridge_error.ErrorKind.deviceNotFound => plain(404),
    bridge_error.ErrorKind.connectionFailed => plain(502),
    bridge_error.ErrorKind.notConnected => plain(409),
    bridge_error.ErrorKind.disconnected => plain(409),
    bridge_error.ErrorKind.hardware => plain(500),
    bridge_error.ErrorKind.timeout => plain(504),
    bridge_error.ErrorKind.invalidParameter => plain(400),
    bridge_error.ErrorKind.invalidInput => plain(400),
    bridge_error.ErrorKind.invalidDeviceId => plain(400),
    bridge_error.ErrorKind.lightLeak => plain(400),
    bridge_error.ErrorKind.operationFailed => plain(500),
    bridge_error.ErrorKind.notSupported => plain(501),
    bridge_error.ErrorKind.busy => plain(409),
    bridge_error.ErrorKind.invalidState => plain(409),
    // The release routes answer it as 409 run_still_paused first.
    bridge_error.ErrorKind.runStillPaused => plain(500),
    bridge_error.ErrorKind.noLockPosition => refusal(
      409,
      'no_lock_position',
      message: 'The guider has no guide-star lock position.',
      layout: ApiErrorLayout.messageAsError,
      carriesRequestId: false,
    ),
    bridge_error.ErrorKind.noStarSelected => refusal(
      409,
      'no_star_selected',
      message: 'The guider has no guide star selected.',
      layout: ApiErrorLayout.messageAsError,
      carriesRequestId: false,
    ),
    bridge_error.ErrorKind.noGuideStarFound => refusal(
      404,
      'guide_star_not_found',
      message:
          'No guide star found in the current frame. Check focus, '
          'exposure length, and that the guide camera is on sky.',
    ),
    bridge_error.ErrorKind.noSequenceLoaded => refusal(
      409,
      'no_sequence_loaded',
      message:
          'No sequence is loaded. Load one first (POST /api/sequencer/load, '
          'or open a sequence in the editor) before starting.',
      layout: ApiErrorLayout.errorAsCode,
      carriesRequestId: false,
    ),
    bridge_error.ErrorKind.depthLockNoSuchGoal => refusal(
      404,
      'depthlock_goal_not_found',
    ),
    bridge_error.ErrorKind.depthLockStaleRevision => refusal(
      409,
      'depthlock_stale_revision',
    ),
    bridge_error.ErrorKind.depthLockUnavailable => refusal(
      503,
      'depthlock_unavailable',
    ),
    // A manual operation (autofocus, centering, polar alignment) or a
    // device move by hand (jog, GoTo, homing, focuser, rotator, filter)
    // refused while a run drives the rig, in the run's words.
    bridge_error.ErrorKind.executorNotIdle => refusal(
      409,
      'sequencer_busy',
      layout: ApiErrorLayout.errorAsCode,
    ),
    // The routes that answer these their own way catch them first.
    bridge_error.ErrorKind.runHeldByAction ||
    bridge_error.ErrorKind.liveStackMisaligned ||
    bridge_error.ErrorKind.liveStackOtherFilter ||
    bridge_error.ErrorKind.liveStackUnreadable ||
    bridge_error.ErrorKind.liveStackTooFewReferenceStars => plain(500),
    bridge_error.ErrorKind.image => plain(500),
    bridge_error.ErrorKind.noImageAvailable => plain(404),
    bridge_error.ErrorKind.exposureCancelled => plain(409),
    bridge_error.ErrorKind.exposureFailed => plain(422),
    bridge_error.ErrorKind.io => plain(500),
    bridge_error.ErrorKind.serialization => plain(500),
    bridge_error.ErrorKind.internal => plain(500),
    bridge_error.ErrorKind.cancelled => plain(409),
    bridge_error.ErrorKind.runtimeInitFailed => plain(500),
  };
}

/// A kind whose payload string is empty would otherwise put an empty
/// `message` on the wire. Never fall back to `e.toString()`: that is the
/// debug form this function exists to keep off the wire.
String _sentence(bridge_error.SkotiqError e) {
  final trimmed = bridgeErrorSentence(e).trim();
  return trimmed.isEmpty ? 'The device reported an unspecified error' : trimmed;
}

/// The wire `error` code for a mapped backend status.
///
/// Only a genuine 500 is `internal_error`. 501, 502 and 504 name the real
/// condition instead: a capability the camera does not have, a driver that is
/// unreachable, a driver that is slow. None of those is a fault of the host,
/// and labeling them one sends a client looking in the wrong place.
String backendErrorCode(int statusCode) => switch (statusCode) {
  501 => 'not_supported',
  502 => 'device_unreachable',
  504 => 'device_timeout',
  >= 500 => 'internal_error',
  _ => 'device_error',
};

/// Validation helpers for headless API request payloads.
///
/// A missing or wrong-type field must become a structured 400 naming the
/// field, never a [TypeError] the trap formats into a 500 body — that leaks
/// stack traces and internal Dart type names to the wire. These helpers raise
/// one [BadRequestError] type that the host's error translation (or
/// per-handler glue) translates. A genuine internal error becomes a 500
/// carrying a request-id reference and never echoes `e.toString()`.

class BadRequestError implements Exception {
  final String field;
  final String expected;
  final String? message;

  BadRequestError({required this.field, required this.expected, this.message});

  @override
  String toString() => 'BadRequestError(field=$field, expected=$expected)';

  String get displayMessage {
    if (message != null) return message!;
    return switch (expected) {
      'string' => '$field is required',
      'number' => '$field is required',
      'integer' => '$field is required',
      'boolean' => '$field is required',
      'object' => '$field is required',
      _ => 'Invalid request',
    };
  }

  Map<String, Object?> toJsonBody() => {
    'error': displayMessage,
    'code': 'invalid_request',
    'field': field,
    'expected': expected,
    if (message != null) 'message': message,
  };
}

/// Handler-level structured failure for fail-closed responses.
///
/// Why: handlers must not return `{'status': 'failed', 'error': e.toString()}`
/// — that ships HTTP 200/500 bodies with leaked Dart type names and stack
/// traces, and confuses clients about whether the operation succeeded. The
/// `errorTranslationMiddleware` catches this exception and renders a
/// non-2xx response with a stable machine-readable `code`, a sanitized
/// human `message`, and an optional `details` map. Full exception detail
/// (if any) goes to the structured log via [cause]/[stackTrace].
class HandlerFailure implements Exception {
  /// Stable machine-readable identifier, e.g. `backup_create_failed`.
  final String code;

  /// Sanitized human-readable summary safe to ship to the caller.
  ///
  /// MUST NOT include `e.toString()` output, stack traces, or internal
  /// Dart type names. Producer-supplied service messages (e.g. a
  /// BackupResult.errorMessage) are acceptable here because they are
  /// curated by the service layer for caller display.
  final String message;

  /// HTTP status code. Defaults to 500 (server-side failure). Use 4xx
  /// only when the caller can fix the request by itself.
  final int statusCode;

  /// Optional caller-visible additional fields (counts, ids, paths, etc.).
  /// Must not contain stack traces or Dart type names.
  final Map<String, Object?>? details;

  /// Underlying cause for log-side diagnostics. NEVER serialized.
  final Object? cause;

  /// Stack trace for log-side diagnostics. NEVER serialized.
  final StackTrace? stackTrace;

  HandlerFailure({
    required this.code,
    required this.message,
    this.statusCode = 500,
    this.details,
    this.cause,
    this.stackTrace,
  });

  @override
  String toString() => 'HandlerFailure(code=$code, status=$statusCode)';

  Map<String, Object?> toJsonBody({String? requestId}) => ApiErrorBody(
    code: code,
    message: message,
    layout: ApiErrorLayout.codeAsError,
    requestId: requestId,
    details: details,
  ).toJson();
}

/// Reads the request body as a JSON object.
///
/// Throws [BadRequestError] if the body is not valid JSON or not a
/// [Map<String, dynamic>] at the top level.
Future<Map<String, dynamic>> readJsonObject(Request request) async {
  final raw = await request.readAsString();
  if (raw.isEmpty) {
    throw BadRequestError(
      field: 'body',
      expected: 'json_object',
      message: 'Request body is empty',
    );
  }
  return _decodeJsonObject(raw);
}

/// Name the keys of [payload] this endpoint understood and the keys it did
/// not, so a caller can see that a misspelled field had no effect.
///
/// Without it, `POST /api/sequencer/update-observer-profile` carrying
/// `focalLengthMm` — the obvious spelling of `telescopeFocalLengthMm` —
/// answers `200 {"status":"ok"}` and drops the value, and the only way to
/// discover that is a later FITS header missing `FOCALLEN`.
///
/// Reporting rather than rejecting is deliberate. A 400 on an unknown key would
/// be the stricter contract, but it turns a forward-compatible client — a phone
/// that auto-updated ahead of its appliance — into a hard failure. Naming the
/// ignored keys costs nothing, breaks nobody, and is enough: the response stops
/// claiming it did something it did not.
///
/// Use it as the body of a settings-style POST:
/// `return jsonOk({'status': 'ok', ...fieldReport(payload, const {...})});`
Map<String, Object?> fieldReport(
  Map<String, dynamic> payload,
  Set<String> understood,
) {
  final applied = payload.keys.where(understood.contains).toList()..sort();
  final ignored = payload.keys.where((k) => !understood.contains(k)).toList()
    ..sort();
  return {
    'applied': applied,
    if (ignored.isNotEmpty) ...{
      'ignored': ignored,
      'warning':
          'These fields are not part of this endpoint and were not applied: '
          '${ignored.join(', ')}. Accepted fields: '
          '${(understood.toList()..sort()).join(', ')}.',
    },
  };
}

/// The settings object a settings POST should read, from either shape a client
/// can reasonably send.
///
/// Several settings GETs on this API answer `{"settings": {...}}`. Reading one
/// and posting it straight back is the obvious client move — and a handler that
/// only reads the top level stores nothing from that body while answering 200.
/// `POST /api/weather/settings` did exactly that: the round trip of its own GET
/// silently disarmed weather safety for a whole night.
///
/// So both shapes are accepted: the envelope its own GET emits, and the flat
/// body older clients send. A body carrying BOTH — a `settings` object AND a
/// top-level key this endpoint understands — is refused, because it holds two
/// answers for one field and no rule picks between them honestly.
///
/// Throws [BadRequestError] naming `settings` when the envelope is present but
/// is not a JSON object.
Map<String, dynamic> settingsBody(
  Map<String, dynamic> payload,
  Set<String> understood,
) {
  if (!payload.containsKey('settings')) return payload;
  final nested = payload['settings'];
  if (nested is! Map<String, dynamic>) {
    throw BadRequestError(
      field: 'settings',
      expected: 'json_object',
      message: 'The settings envelope must be a JSON object',
    );
  }
  final alsoAtTopLevel = payload.keys.where(understood.contains).toList()
    ..sort();
  if (alsoAtTopLevel.isNotEmpty) {
    throw BadRequestError(
      field: 'settings',
      expected: 'json_object',
      message:
          'This body carries a settings envelope and the top-level fields '
          '${alsoAtTopLevel.join(', ')}. Send one or the other, not both.',
    );
  }
  return nested;
}

/// Refuse a settings write that would store nothing, naming what was sent.
///
/// A write that changed nothing must never answer "updated". Call this after
/// [settingsBody] and before touching the store; [readOnly] names keys a GET
/// echoes back that are not settings (a row `id`), so round-tripping a GET
/// document is not mistaken for a misspelling.
///
/// Returns the understood keys, sorted — the honest `applied` list for the
/// response.
List<String> requireSettingsFields(
  Map<String, dynamic> body,
  Set<String> understood, {
  Set<String> readOnly = const {},
}) {
  final applied = body.keys.where(understood.contains).toList()..sort();
  if (applied.isNotEmpty) return applied;
  final sent = body.keys.where((k) => !readOnly.contains(k)).toList()..sort();
  throw BadRequestError(
    field: 'settings',
    expected: understood.isEmpty
        ? 'settings_field'
        : (understood.toList()..sort()).join('|'),
    message: sent.isEmpty
        ? 'This request names no setting to change. Accepted fields: '
              '${(understood.toList()..sort()).join(', ')}.'
        : 'None of the fields sent is a setting this endpoint stores: '
              '${sent.join(', ')}. Accepted fields: '
              '${(understood.toList()..sort()).join(', ')}.',
  );
}

/// Reads an optional JSON-object body. An absent or whitespace-only body maps
/// to an empty object; a supplied body is held to the same strict contract as
/// [readJsonObject]. This is for POST endpoints whose entire payload is
/// optional—it must not turn malformed JSON into a plausible default request.
Future<Map<String, dynamic>> readJsonObjectOrEmpty(Request request) async {
  final raw = await request.readAsString();
  if (raw.trim().isEmpty) return <String, dynamic>{};
  return _decodeJsonObject(raw);
}

Map<String, dynamic> _decodeJsonObject(String raw) {
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException catch (e) {
    throw BadRequestError(
      field: 'body',
      expected: 'valid_json',
      message: 'Malformed JSON: ${e.message}',
    );
  }
  if (decoded is! Map<String, dynamic>) {
    throw BadRequestError(
      field: 'body',
      expected: 'json_object',
      message: 'Top-level JSON value must be an object',
    );
  }
  return decoded;
}

/// Required string. Empty strings throw unless [allowEmpty] is true.
String requireString(
  Map<String, dynamic> payload,
  String field, {
  bool allowEmpty = false,
  int? maxLength,
}) {
  final value = payload[field];
  if (value == null) {
    throw BadRequestError(field: field, expected: 'string');
  }
  if (value is! String) {
    throw BadRequestError(field: field, expected: 'string');
  }
  if (!allowEmpty && value.isEmpty) {
    throw BadRequestError(
      field: field,
      expected: 'string',
      message: 'Value must not be empty',
    );
  }
  if (maxLength != null && value.length > maxLength) {
    throw BadRequestError(
      field: field,
      expected: 'string',
      message: 'Value exceeds maximum length of $maxLength',
    );
  }
  return value;
}

String? optionalString(
  Map<String, dynamic> payload,
  String field, {
  bool allowEmpty = false,
  int? maxLength,
}) {
  final value = payload[field];
  if (value == null) return null;
  if (value is! String) {
    throw BadRequestError(field: field, expected: 'string');
  }
  if (!allowEmpty && value.isEmpty) {
    return null;
  }
  if (maxLength != null && value.length > maxLength) {
    throw BadRequestError(
      field: field,
      expected: 'string',
      message: 'Value exceeds maximum length of $maxLength',
    );
  }
  return value;
}

int requireInt(
  Map<String, dynamic> payload,
  String field, {
  int? min,
  int? max,
}) {
  final value = payload[field];
  if (value == null) {
    throw BadRequestError(field: field, expected: 'integer');
  }
  int parsed;
  if (value is int) {
    parsed = value;
  } else if (value is double &&
      value.isFinite &&
      value == value.toInt().toDouble()) {
    parsed = value.toInt();
  } else if (value is String) {
    final maybe = int.tryParse(value);
    if (maybe == null) {
      throw BadRequestError(field: field, expected: 'integer');
    }
    parsed = maybe;
  } else {
    throw BadRequestError(field: field, expected: 'integer');
  }
  _checkRange(field, parsed.toDouble(), min?.toDouble(), max?.toDouble());
  return parsed;
}

int? optionalInt(
  Map<String, dynamic> payload,
  String field, {
  int? min,
  int? max,
}) {
  final value = payload[field];
  if (value == null) return null;
  return requireInt(payload, field, min: min, max: max);
}

double requireDouble(
  Map<String, dynamic> payload,
  String field, {
  double? min,
  double? max,
}) {
  final value = payload[field];
  if (value == null) {
    throw BadRequestError(field: field, expected: 'number');
  }
  double parsed;
  if (value is num) {
    parsed = value.toDouble();
  } else if (value is String) {
    final maybe = double.tryParse(value);
    if (maybe == null) {
      throw BadRequestError(field: field, expected: 'number');
    }
    parsed = maybe;
  } else {
    throw BadRequestError(field: field, expected: 'number');
  }
  if (!parsed.isFinite) {
    throw BadRequestError(
      field: field,
      expected: 'number',
      message: 'Value must be finite',
    );
  }
  _checkRange(field, parsed, min, max);
  return parsed;
}

double? optionalDouble(
  Map<String, dynamic> payload,
  String field, {
  double? min,
  double? max,
}) {
  final value = payload[field];
  if (value == null) return null;
  return requireDouble(payload, field, min: min, max: max);
}

bool requireBool(Map<String, dynamic> payload, String field) {
  final value = payload[field];
  if (value == null) {
    throw BadRequestError(field: field, expected: 'boolean');
  }
  if (value is bool) return value;
  if (value is String) {
    final lower = value.toLowerCase();
    if (lower == 'true' || lower == '1' || lower == 'yes') return true;
    if (lower == 'false' || lower == '0' || lower == 'no') return false;
  }
  throw BadRequestError(field: field, expected: 'boolean');
}

bool? optionalBool(Map<String, dynamic> payload, String field) {
  final value = payload[field];
  if (value == null) return null;
  return requireBool(payload, field);
}

Map<String, dynamic> requireObject(Map<String, dynamic> payload, String field) {
  final value = payload[field];
  if (value == null) {
    throw BadRequestError(field: field, expected: 'object');
  }
  if (value is! Map<String, dynamic>) {
    throw BadRequestError(field: field, expected: 'object');
  }
  return value;
}

Map<String, dynamic>? optionalObject(
  Map<String, dynamic> payload,
  String field,
) {
  final value = payload[field];
  if (value == null) return null;
  if (value is! Map<String, dynamic>) {
    throw BadRequestError(field: field, expected: 'object');
  }
  return value;
}

List<T> requireList<T>(Map<String, dynamic> payload, String field) {
  final value = payload[field];
  if (value == null) {
    throw BadRequestError(field: field, expected: 'array');
  }
  if (value is! List) {
    throw BadRequestError(field: field, expected: 'array');
  }
  for (final element in value) {
    if (element is! T) {
      throw BadRequestError(field: field, expected: 'array<${T.toString()}>');
    }
  }
  return value.cast<T>();
}

List<T>? optionalList<T>(Map<String, dynamic> payload, String field) {
  if (payload[field] == null) return null;
  return requireList<T>(payload, field);
}

/// Optional `{ "<key>": <number> }` object — e.g. a per-filter exposure floor.
/// Absent or null yields an empty map. A bad entry names its own path
/// (`perFilterMinSecs.L`) so the client knows which key to fix.
Map<String, double> optionalStringDoubleMap(
  Map<String, dynamic> payload,
  String field,
) {
  final value = payload[field];
  if (value == null) return const {};
  if (value is! Map) {
    throw BadRequestError(field: field, expected: 'object');
  }
  final parsed = <String, double>{};
  value.forEach((key, entry) {
    if (entry is! num) {
      throw BadRequestError(field: '$field.$key', expected: 'number');
    }
    parsed[key.toString()] = entry.toDouble();
  });
  return parsed;
}

/// Optional `{ "<key>": <bool> }` object — e.g. a per-filter enable flag.
Map<String, bool> optionalStringBoolMap(
  Map<String, dynamic> payload,
  String field,
) {
  final value = payload[field];
  if (value == null) return const {};
  if (value is! Map) {
    throw BadRequestError(field: field, expected: 'object');
  }
  final parsed = <String, bool>{};
  value.forEach((key, entry) {
    if (entry is! bool) {
      throw BadRequestError(field: '$field.$key', expected: 'boolean');
    }
    parsed[key.toString()] = entry;
  });
  return parsed;
}

/// Optional `{ "<outer>": { "<inner>": <number> } }` object — e.g. carried-over
/// integration keyed by target and then by filter.
Map<String, Map<String, double>> optionalNestedDoubleMap(
  Map<String, dynamic> payload,
  String field,
) {
  final value = payload[field];
  if (value == null) return const {};
  if (value is! Map) {
    throw BadRequestError(field: field, expected: 'object');
  }
  final parsed = <String, Map<String, double>>{};
  value.forEach((outerKey, inner) {
    if (inner is! Map) {
      throw BadRequestError(field: '$field.$outerKey', expected: 'object');
    }
    final entries = <String, double>{};
    inner.forEach((innerKey, entry) {
      if (entry is! num) {
        throw BadRequestError(
          field: '$field.$outerKey.$innerKey',
          expected: 'number',
        );
      }
      entries[innerKey.toString()] = entry.toDouble();
    });
    parsed[outerKey.toString()] = entries;
  });
  return parsed;
}

/// A whole-number path parameter. [raw] is the segment as routed; [field]
/// names it in the 400 a malformed one gets. A [positive] id refuses zero and
/// below.
int requirePathInt(String raw, String field, {bool positive = false}) {
  final parsed = int.tryParse(raw);
  if (parsed == null || (positive && parsed < 1)) {
    throw BadRequestError(
      field: field,
      expected: positive ? 'positive integer' : 'integer',
      message:
          '$field must be ${positive ? 'a positive integer' : 'an integer'}, '
          'got "$raw"',
    );
  }
  return parsed;
}

// Query-string parameter helpers (GET / query endpoints).
//
// Why a separate family from the JSON-body helpers above: query values arrive
// as a `Map<String, String>` where a MISSING key and an EMPTY value both read
// as "not supplied" for endpoints that document a default. These helpers fail
// closed — a value that IS supplied but is malformed (unparseable, NaN /
// Infinity, out of range, or non-whole for an int) raises [BadRequestError]
// BEFORE any DAO / backend / service call, rather than mapping garbage onto
// the default or forwarding a NaN downstream. Absence (or empty) still yields
// the documented default via the `optional*` variants returning null.

/// Required finite [double] query parameter. Throws [BadRequestError] when the
/// key is absent/empty, unparseable, non-finite (NaN/Infinity), or outside
/// the inclusive [min]/[max] bounds.
double requireQueryDouble(
  Map<String, String> query,
  String field, {
  double? min,
  double? max,
}) {
  final raw = query[field];
  if (raw == null || raw.isEmpty) {
    throw BadRequestError(field: field, expected: 'number');
  }
  final parsed = double.tryParse(raw);
  if (parsed == null) {
    throw BadRequestError(
      field: field,
      expected: 'number',
      message: '$field must be a number, got "$raw"',
    );
  }
  if (!parsed.isFinite) {
    throw BadRequestError(
      field: field,
      expected: 'number',
      message: '$field must be a finite number',
    );
  }
  _checkRange(field, parsed, min, max);
  return parsed;
}

/// Optional finite [double] query parameter. Returns null when the key is
/// absent or empty (the caller then applies the documented default);
/// otherwise validates exactly as [requireQueryDouble].
double? optionalQueryDouble(
  Map<String, String> query,
  String field, {
  double? min,
  double? max,
}) {
  final raw = query[field];
  if (raw == null || raw.isEmpty) return null;
  return requireQueryDouble(query, field, min: min, max: max);
}

/// Required whole [int] query parameter. Throws [BadRequestError] when the key
/// is absent/empty, not a whole integer (e.g. `5.0`, `3e2`, `abc`), or outside
/// the inclusive [min]/[max] bounds.
int requireQueryInt(
  Map<String, String> query,
  String field, {
  int? min,
  int? max,
}) {
  final raw = query[field];
  if (raw == null || raw.isEmpty) {
    throw BadRequestError(field: field, expected: 'integer');
  }
  final parsed = int.tryParse(raw);
  if (parsed == null) {
    throw BadRequestError(
      field: field,
      expected: 'integer',
      message: '$field must be an integer, got "$raw"',
    );
  }
  _checkRange(field, parsed.toDouble(), min?.toDouble(), max?.toDouble());
  return parsed;
}

/// Optional whole [int] query parameter. Returns null when the key is absent or
/// empty (the caller then applies the documented default); otherwise validates
/// exactly as [requireQueryInt].
int? optionalQueryInt(
  Map<String, String> query,
  String field, {
  int? min,
  int? max,
}) {
  final raw = query[field];
  if (raw == null || raw.isEmpty) return null;
  return requireQueryInt(query, field, min: min, max: max);
}

/// Optional strict-boolean query parameter. Returns null when the key is absent
/// or empty. Accepts the same tokens as [requireBool] (`true`/`1`/`yes`,
/// `false`/`0`/`no`, case-insensitive); any other supplied value throws
/// [BadRequestError] rather than silently collapsing to false.
bool? optionalQueryBool(Map<String, String> query, String field) {
  final raw = query[field];
  if (raw == null || raw.isEmpty) return null;
  final lower = raw.toLowerCase();
  if (lower == 'true' || lower == '1' || lower == 'yes') return true;
  if (lower == 'false' || lower == '0' || lower == 'no') return false;
  throw BadRequestError(field: field, expected: 'boolean');
}

void _checkRange(String field, double value, double? min, double? max) {
  if (min != null && value < min) {
    throw BadRequestError(
      field: field,
      expected: 'number',
      message: 'Value must be >= $min',
    );
  }
  if (max != null && value > max) {
    throw BadRequestError(
      field: field,
      expected: 'number',
      message: 'Value must be <= $max',
    );
  }
}
