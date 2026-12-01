/// The answer of a route that stores one row.
library;

import '../wire/json_fields.dart';

/// What a route that stored one row did (`created`, `saved`) and the id of
/// the row.
class StoredRow {
  const StoredRow(this.status, this.id);

  final String status;
  final int id;

  Map<String, Object?> toJson() => {'status': status, 'id': id};

  factory StoredRow.fromJson(Map<String, dynamic> json) => StoredRow(
    requiredString(json, 'status', 'stored row'),
    requiredInt(json, 'id', 'stored row', min: 1),
  );
}

/// The answer of `POST /api/profiles`: the id of the saved profile, written
/// as a decimal string.
class ProfileSaved {
  const ProfileSaved(this.id);

  final int id;

  Map<String, Object?> toJson() => {'status': 'saved', 'id': '$id'};

  factory ProfileSaved.fromJson(Map<String, dynamic> json) {
    final rawId = json['id'];
    final id = rawId == null ? null : int.tryParse('$rawId');
    if (id == null || id <= 0) {
      throw const FormatException(
        'Profile save response did not contain a valid positive id',
      );
    }
    return ProfileSaved(id);
  }
}
