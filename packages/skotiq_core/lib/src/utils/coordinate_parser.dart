/// Utility class for parsing astronomical coordinates in various formats
class CoordinateParser {
  /// Parse RA string to hours (decimal)
  /// Supports formats:
  /// - HH:MM:SS.ss or HH:MM:SS, or HH:MM.m
  /// - HHhMMmSSs or HH MM SS
  /// - Decimal hours (e.g., 12.5)
  /// - Decimal degrees if value > 24 (heuristic) or explicitly suffixed (deg, d, °)
  ///
  /// Returns null if parsing fails or value is out of range.
  static double? parseRa(String input) {
    if (input.trim().isEmpty) return null;

    final trimmed = input.trim();
    final lower = trimmed.toLowerCase();

    // Explicit degrees suffix (common copy/paste format)
    if (lower.endsWith('deg') || lower.endsWith('°') || lower.endsWith('d')) {
      var degText = lower;
      if (degText.endsWith('deg')) {
        degText = degText.substring(0, degText.length - 3).trim();
      } else {
        degText = degText.substring(0, degText.length - 1).trim();
      }
      final deg = double.tryParse(degText);
      if (deg != null && deg.isFinite && deg >= 0 && deg <= 360) {
        return (deg % 360) / 15.0;
      }
      return null;
    }

    final decimal = double.tryParse(trimmed);
    if (decimal != null && decimal.isFinite) {
      if (decimal >= 0 && decimal < 24) {
        return decimal;
      }
      // Heuristic: if value looks like degrees, convert to hours.
      if (decimal > 24 && decimal <= 360) {
        return (decimal % 360) / 15.0;
      }
      return null;
    }

    final cleaned = lower
        .replaceAll('h', ':')
        .replaceAll('m', ':')
        .replaceAll('s', '')
        .replaceAll(' ', ':')
        .replaceAll(RegExp(r':+'), ':')
        .replaceAll(RegExp(r'^:|:$'), '');

    final parts = cleaned.split(':');
    if (parts.isEmpty || parts.length > 3) return null;

    try {
      final hours = int.parse(parts[0]);
      final minutes = _minutes(parts);
      final seconds = parts.length > 2 ? double.parse(parts[2]) : 0.0;

      if (hours < 0 || hours >= 24) return null;
      if (!(minutes >= 0 && minutes < 60)) return null;
      if (seconds < 0 || seconds >= 60) return null;

      return hours + minutes / 60.0 + seconds / 3600.0;
    } on FormatException {
      // Unparseable input is `null` by contract; the field shows the
      // validation message.
      return null;
    }
  }

  /// Parse Dec string to degrees (decimal)
  /// Supports formats:
  /// - +DD:MM:SS.ss or -DD:MM:SS.ss, or ±DD:MM.m
  /// - DD°MM'SS" or DD MM SS
  /// - Decimal degrees (e.g., +45.5 or -12.75)
  ///
  /// Returns null if parsing fails or value is out of range [-90, 90]
  static double? parseDec(String input) {
    if (input.trim().isEmpty) return null;

    final trimmed = input.trim();
    final lower = trimmed.toLowerCase();

    final decimal = double.tryParse(trimmed);
    if (decimal != null && decimal.isFinite) {
      if (decimal >= -90 && decimal <= 90) {
        return decimal;
      }
      return null;
    }

    final isNegative = lower.startsWith('-');
    final cleaned = lower
        .replaceAll('+', '')
        .replaceAll('-', '')
        .replaceAll('°', ':')
        .replaceAll('d', ':')
        .replaceAll('\'', ':')
        .replaceAll('m', ':')
        .replaceAll('"', '')
        .replaceAll('s', '')
        .replaceAll(' ', ':')
        .replaceAll(RegExp(r':+'), ':')
        .replaceAll(RegExp(r'^:|:$'), '');

    final parts = cleaned.split(':');
    if (parts.isEmpty || parts.length > 3) return null;

    try {
      final degrees = int.parse(parts[0]);
      final minutes = _minutes(parts);
      final seconds = parts.length > 2 ? double.parse(parts[2]) : 0.0;

      if (degrees < 0 || degrees > 90) return null;
      if (!(minutes >= 0 && minutes < 60)) return null;
      if (seconds < 0 || seconds >= 60) return null;

      final result = degrees + minutes / 60.0 + seconds / 3600.0;
      if (result > 90) return null;
      return isNegative ? -result : result;
    } on FormatException {
      return null;
    }
  }

  /// The minutes field of split sexagesimal [parts]: whole minutes, or
  /// decimal minutes when they are the last field (`05:34.5`).
  static num _minutes(List<String> parts) {
    if (parts.length < 2) return 0;
    return parts.length == 2 ? double.parse(parts[1]) : int.parse(parts[1]);
  }

  /// RA from imported data (CSV, calendar, alert feeds) in decimal hours.
  ///
  /// Unlike [parseRa], a plain decimal is always hours: a value of 24 or more
  /// is refused rather than read as degrees, so a malformed row never points
  /// the run at a different target. A trailing `Z`/`UTC` marker (Telescopius
  /// writes `HHhMMmSS.SsZZ`) is ignored.
  static double? parseCatalogRa(String raw) {
    final text = raw
        .trim()
        .replaceFirst(RegExp(r'(?:z|utc)+$', caseSensitive: false), '')
        .trim();
    if (text.isEmpty) return null;
    final decimal = double.tryParse(text);
    if (decimal != null && !text.contains(RegExp(r'[hHmMsS:]'))) {
      return decimal.isFinite && decimal >= 0 && decimal < 24 ? decimal : null;
    }
    return parseRa(text);
  }

  /// Dec from imported data in decimal degrees, as [parseDec] with the
  /// typographic prime and double-prime marks read as `'` and `"`.
  static double? parseCatalogDec(String raw) {
    final text = raw
        .trim()
        .replaceAll('′', "'")
        .replaceAll('″', '"')
        .replaceAll('”', '"');
    if (text.isEmpty) return null;
    final decimal = double.tryParse(text);
    if (decimal != null && !text.contains(RegExp(r'''[°dDmM':\s"]'''))) {
      return decimal.isFinite && decimal >= -90 && decimal <= 90
          ? decimal
          : null;
    }
    return parseDec(text);
  }
}
