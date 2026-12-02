/// The answer of a route that stores one row.
library;

import '../wire/json_fields.dart';
import 'request_body.dart';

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

/// `CatalogApi.download`: the catalog [name] the host fetches.
class CatalogDownloadRequest {
  const CatalogDownloadRequest({required this.name});

  final String name;

  Map<String, Object?> toJson() => {'name': name};

  factory CatalogDownloadRequest.fromBody(RequestBody body) =>
      CatalogDownloadRequest(name: body.requireString('name'));
}

/// `DarkroomDeliveryApi.acknowledgeDelivery`: peer [peerId] holds artifact
/// [artifactId] with [checksum].
class DeliveryAcknowledgement {
  const DeliveryAcknowledgement({
    required this.peerId,
    required this.artifactId,
    required this.checksum,
  });

  final String peerId;
  final String artifactId;
  final String checksum;

  Map<String, Object?> toJson() => {
    'peerId': peerId,
    'artifactId': artifactId,
    'checksum': checksum,
  };

  factory DeliveryAcknowledgement.fromBody(RequestBody body) =>
      DeliveryAcknowledgement(
        peerId: body.requireString('peerId'),
        artifactId: body.requireString('artifactId'),
        checksum: body.requireString('checksum'),
      );
}

/// `FileSystemApi.validateDirectory`: whether [path] on the host is a usable
/// folder; [create] makes it first.
class DirectoryCheckRequest {
  const DirectoryCheckRequest({
    this.path = '',
    this.mustExist = false,
    this.mustBeWritable = false,
    this.create = false,
  });

  final String path;
  final bool mustExist;
  final bool mustBeWritable;
  final bool create;

  Map<String, Object?> toJson() => {
    'path': path,
    'mustExist': mustExist,
    'mustBeWritable': mustBeWritable,
    'create': create,
  };

  factory DirectoryCheckRequest.fromBody(RequestBody body) =>
      DirectoryCheckRequest(
        path: body.optionalString('path', allowEmpty: true) ?? '',
        mustExist: body.optionalBool('mustExist') ?? false,
        mustBeWritable: body.optionalBool('mustBeWritable') ?? false,
        create: body.optionalBool('create') ?? false,
      );
}
