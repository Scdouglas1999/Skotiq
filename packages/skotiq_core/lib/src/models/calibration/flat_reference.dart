import 'package:path/path.dart' as p;

/// The flat a light frame is corrected with, and when those flats were taken.
///
/// [takenFrom] and [takenTo] are the capture times of the flats themselves,
/// not of a master built from them later: a master built tonight from flats
/// of last month is a month old.
class FlatReference {
  const FlatReference({
    required this.path,
    required this.takenFrom,
    required this.takenTo,
    this.lightTakenAt,
  });

  /// The master flat on the host's disk.
  final String path;

  /// The first and last flat's capture time, UTC; equal for a master that
  /// states one date.
  final DateTime takenFrom;
  final DateTime takenTo;

  /// When the light frame it corrects was taken, UTC; null when unknown.
  final DateTime? lightTakenAt;

  String get fileName => p.basename(path.replaceAll(r'\', '/'));

  /// How long before the light the flats were taken: zero when the light
  /// falls inside the flats' capture window, negative when the flats were
  /// taken after it. Null when the light's time is unknown.
  Duration? get ageAtLight {
    final light = lightTakenAt;
    if (light == null) return null;
    if (light.isAfter(takenTo)) return light.difference(takenTo);
    if (light.isBefore(takenFrom)) return light.difference(takenFrom);
    return Duration.zero;
  }

  Map<String, Object?> toJson() => {
    'path': path,
    'takenFrom': takenFrom.toUtc().toIso8601String(),
    'takenTo': takenTo.toUtc().toIso8601String(),
    'lightTakenAt': lightTakenAt?.toUtc().toIso8601String(),
  };

  /// Null for a value without a path or the flats' dates.
  static FlatReference? fromJson(Object? json) {
    if (json is! Map) return null;
    DateTime? time(Object? value) =>
        value is String ? DateTime.tryParse(value)?.toUtc() : null;
    final path = json['path'];
    final from = time(json['takenFrom']);
    final to = time(json['takenTo']);
    if (path is! String || path.isEmpty || from == null || to == null) {
      return null;
    }
    return FlatReference(
      path: path,
      takenFrom: from,
      takenTo: to,
      lightTakenAt: time(json['lightTakenAt']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is FlatReference &&
      other.path == path &&
      other.takenFrom == takenFrom &&
      other.takenTo == takenTo &&
      other.lightTakenAt == lightTakenAt;

  @override
  int get hashCode => Object.hash(path, takenFrom, takenTo, lightTakenAt);
}
