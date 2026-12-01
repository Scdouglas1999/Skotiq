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
