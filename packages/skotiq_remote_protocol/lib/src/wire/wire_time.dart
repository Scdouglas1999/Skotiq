/// The one form an instant takes on the wire, and the one reader of an
/// ISO 8601 instant.
library;

/// Writes an instant for the wire.
extension WireTime on DateTime {
  /// This instant as UTC ISO 8601 with a `Z`, whatever zone the value is in.
  ///
  /// A host and the client reading it are not always in one time zone, and a
  /// local time sent without an offset reads as the reader's own local time.
  String toWireTime() => toUtc().toIso8601String();
}

/// What an ISO 8601 string with no offset names. The writer decides it, so
/// each reader says whose strings it reads.
enum Offsetless {
  /// A UTC instant: Rust's chrono times that the native bridge passes on.
  utc,

  /// The writer's local wall-clock time: Dart's `toIso8601String()` of a
  /// local `DateTime`, as persisted JSON written before [WireTime] holds.
  local,
}

final RegExp _explicitOffset = RegExp(r'(?:[zZ]|[+-]\d{2}:?\d{2})$');

/// [raw] as the instant it names, or null when it is null or not ISO 8601.
///
/// A string with an offset reads as a UTC value. One without reads by
/// [offsetless]: as a UTC value, or as a local value the way
/// `DateTime.parse` reads it.
DateTime? tryParseInstant(String? raw, {required Offsetless offsetless}) {
  if (raw == null) return null;
  switch (offsetless) {
    case Offsetless.local:
      return DateTime.tryParse(raw);
    case Offsetless.utc:
      final trimmed = raw.trim();
      return DateTime.tryParse(
        _explicitOffset.hasMatch(trimmed) ? trimmed : '${trimmed}Z',
      )?.toUtc();
  }
}

/// [tryParseInstant] for a string that must hold an instant; throws a
/// [FormatException] when it does not.
DateTime parseInstant(String raw, {required Offsetless offsetless}) =>
    tryParseInstant(raw, offsetless: offsetless) ??
    (throw FormatException('Not an ISO 8601 instant', raw));

/// Reads a wire time as the reader's local time, or null when [raw] is not a
/// timestamp.
///
/// A host from before [WireTime] sent its local wall-clock time with no
/// offset. That form still parses, as the same wall-clock time here: right
/// when host and reader share a zone, which is all such a host could ever
/// show correctly.
DateTime? tryParseWireTime(String raw) =>
    tryParseInstant(raw, offsetless: Offsetless.local)?.toLocal();

/// [tryParseWireTime] for a field that must hold a timestamp.
DateTime parseWireTime(String raw) =>
    parseInstant(raw, offsetless: Offsetless.local).toLocal();
