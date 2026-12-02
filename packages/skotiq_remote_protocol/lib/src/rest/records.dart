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

/// A route that turns one thing on or off: a sequence node
/// (`SequenceManagementApi.setNodeEnabled`), the replay recorder
/// (`ReplayDebugApi.setEnabled`).
class EnabledUpdate {
  const EnabledUpdate({required this.enabled});

  final bool enabled;

  Map<String, Object?> toJson() => {'enabled': enabled};

  factory EnabledUpdate.fromBody(RequestBody body) =>
      EnabledUpdate(enabled: body.requireBool('enabled'));
}

/// `SequenceManagementApi.duplicateSequence`: the copy's name, as [newName] or
/// [name] ("Copy" when neither).
class SequenceDuplicateRequest {
  const SequenceDuplicateRequest({this.newName, this.name});

  final String? newName;
  final String? name;

  Map<String, Object?> toJson() => {'newName': ?newName, 'name': ?name};

  factory SequenceDuplicateRequest.fromBody(RequestBody body) =>
      SequenceDuplicateRequest(
        newName: body.optionalString('newName'),
        name: body.optionalString('name'),
      );
}

/// `AnalyticsApi.endSession`: how the session ended, a `SessionStatus` token
/// (completed when absent).
class AnalyticsSessionEnd {
  const AnalyticsSessionEnd({this.status});

  final String? status;

  Map<String, Object?> toJson() => {'status': ?status};

  factory AnalyticsSessionEnd.fromBody(RequestBody body) =>
      AnalyticsSessionEnd(status: body.optionalString('status'));
}

/// `CalibrationApi.recordFlat`: one flat the wizard took, kept to suggest the
/// next exposure. Absent: histogram target 50, gain 0, binning 1.
class FlatHistoryRecord {
  const FlatHistoryRecord({
    required this.filter,
    required this.exposureDuration,
    required this.adu,
    this.histogramTarget = 50.0,
    this.gain = 0,
    this.binning = 1,
    this.panelBrightness,
    this.skyAduRate,
    this.twilightPhase,
    this.equipmentProfileId,
  });

  final String filter;
  final double exposureDuration;
  final int adu;
  final double histogramTarget;
  final int gain;
  final int binning;
  final int? panelBrightness;
  final double? skyAduRate;
  final String? twilightPhase;
  final int? equipmentProfileId;

  Map<String, Object?> toJson() => {
    'filter': filter,
    'exposureDuration': exposureDuration,
    'adu': adu,
    'histogramTarget': histogramTarget,
    'gain': gain,
    'binning': binning,
    'panelBrightness': ?panelBrightness,
    'skyAduRate': ?skyAduRate,
    'twilightPhase': ?twilightPhase,
    'equipmentProfileId': ?equipmentProfileId,
  };

  factory FlatHistoryRecord.fromBody(RequestBody body) => FlatHistoryRecord(
    filter: body.requireString('filter'),
    exposureDuration: body.requireDouble('exposureDuration', min: 0),
    adu: body.requireInt('adu', min: 0),
    histogramTarget: body.optionalDouble('histogramTarget') ?? 50.0,
    gain: body.optionalInt('gain') ?? 0,
    binning: body.optionalInt('binning', min: 1) ?? 1,
    panelBrightness: body.optionalInt('panelBrightness', min: 0, max: 65535),
    skyAduRate: body.optionalDouble('skyAduRate'),
    twilightPhase: body.optionalString('twilightPhase'),
    equipmentProfileId: body.optionalInt('equipmentProfileId'),
  );
}

/// `CalibrationApi.endOfNightImagingEnded`: why imaging ended early ([reason],
/// obstruction when absent).
class EndOfNightImagingEnded {
  const EndOfNightImagingEnded({this.reason = 'obstruction'});

  final String reason;

  Map<String, Object?> toJson() => {'reason': reason};

  factory EndOfNightImagingEnded.fromBody(RequestBody body) =>
      EndOfNightImagingEnded(
        reason: body.optionalString('reason') ?? 'obstruction',
      );
}
