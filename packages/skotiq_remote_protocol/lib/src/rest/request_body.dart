/// How the host reads a request body: [RequestBody] over the decoded JSON
/// object, whose readers throw one [BadRequestError] naming the field. A
/// request class's `fromBody` reads its words through it, so the words a
/// client encodes and the host reads live in one class.
library;

/// A request field that is missing or has the wrong shape. The host answers
/// it with a 400 carrying [toJsonBody].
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

/// A decoded request body. Unknown keys are allowed; each reader checks only
/// its own field.
extension type const RequestBody(Map<String, dynamic> json) {
  /// Whether the body names [field] at all (null included).
  bool has(String field) => json.containsKey(field);

  /// Required string. Empty strings throw unless [allowEmpty] is true.
  String requireString(
    String field, {
    bool allowEmpty = false,
    int? maxLength,
  }) {
    final value = json[field];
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

  /// Optional string; an empty one reads as absent unless [allowEmpty].
  String? optionalString(
    String field, {
    bool allowEmpty = false,
    int? maxLength,
  }) {
    final value = json[field];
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

  /// Required whole number; a whole double or a numeric string is taken.
  int requireInt(String field, {int? min, int? max}) {
    final value = json[field];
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
    checkRange(field, parsed.toDouble(), min?.toDouble(), max?.toDouble());
    return parsed;
  }

  int? optionalInt(String field, {int? min, int? max}) {
    if (json[field] == null) return null;
    return requireInt(field, min: min, max: max);
  }

  /// Required finite number; a numeric string is taken.
  double requireDouble(String field, {double? min, double? max}) {
    final value = json[field];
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
    checkRange(field, parsed, min, max);
    return parsed;
  }

  double? optionalDouble(String field, {double? min, double? max}) {
    if (json[field] == null) return null;
    return requireDouble(field, min: min, max: max);
  }

  /// Required boolean; `true`/`1`/`yes` and `false`/`0`/`no` strings are
  /// taken, in any case.
  bool requireBool(String field) {
    final value = json[field];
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

  bool? optionalBool(String field) {
    if (json[field] == null) return null;
    return requireBool(field);
  }

  Map<String, dynamic> requireObject(String field) {
    final value = json[field];
    if (value is! Map<String, dynamic>) {
      throw BadRequestError(field: field, expected: 'object');
    }
    return value;
  }

  Map<String, dynamic>? optionalObject(String field) {
    final value = json[field];
    if (value == null) return null;
    if (value is! Map<String, dynamic>) {
      throw BadRequestError(field: field, expected: 'object');
    }
    return value;
  }

  /// Required object read by [fromJson]. A shape [fromJson] refuses (a
  /// [FormatException], or a [TypeError] from a missing or mistyped value)
  /// is a 400 naming [field].
  T requireDecoded<T>(String field, T Function(Map<String, dynamic>) fromJson) {
    final value = json[field];
    if (value is! Map) {
      throw BadRequestError(field: field, expected: 'object');
    }
    try {
      return fromJson(value.cast<String, dynamic>());
    } on FormatException catch (e) {
      throw BadRequestError(
        field: field,
        expected: 'object',
        message: e.message,
      );
    } on TypeError {
      throw BadRequestError(
        field: field,
        expected: 'object',
        message: '$field is missing a required value or has the wrong type',
      );
    }
  }

  List<T> requireList<T>(String field) {
    final value = json[field];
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

  List<T>? optionalList<T>(String field) {
    if (json[field] == null) return null;
    return requireList<T>(field);
  }

  /// Optional `{ "<key>": <number> }` object; absent or null reads empty. A
  /// bad entry names its own path (`perFilterMinSecs.L`).
  Map<String, double> optionalStringDoubleMap(String field) {
    final value = json[field];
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

  /// Optional `{ "<key>": <bool> }` object; absent or null reads empty.
  Map<String, bool> optionalStringBoolMap(String field) {
    final value = json[field];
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

  /// Optional `{ "<outer>": { "<inner>": <number> } }` object; absent or null
  /// reads empty.
  Map<String, Map<String, double>> optionalNestedDoubleMap(String field) {
    final value = json[field];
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

  /// Refuses [value] outside the inclusive [min]..[max].
  static void checkRange(String field, double value, double? min, double? max) {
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
}
