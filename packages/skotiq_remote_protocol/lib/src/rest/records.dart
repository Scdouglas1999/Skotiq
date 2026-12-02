/// The answer of a route that stores one row.
library;

import '../wire/json_fields.dart';
import '../wire/wire_time.dart';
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

/// `ProfileApi.saveProfile`: the profile as the profile wire carries it, and
/// optionally the names of the [fields] the caller changed, laid over the
/// host's current row.
class ProfileSaveRequest {
  const ProfileSaveRequest({required this.profile, this.fields});

  final Map<String, dynamic> profile;
  final List<String>? fields;

  Map<String, Object?> toJson() => {'profile': profile, 'fields': ?fields};

  factory ProfileSaveRequest.fromBody(RequestBody body) {
    final profile = body.requireObject('profile');
    final raw = body.json['fields'];
    if (raw != null && (raw is! List || raw.any((field) => field is! String))) {
      throw BadRequestError(
        field: 'fields',
        expected: 'array of profile field names',
      );
    }
    return ProfileSaveRequest(
      profile: profile,
      fields: (raw as List?)?.cast<String>(),
    );
  }
}

/// `ProfileApi.reorderProfiles`: every profile id in its new order. An id
/// may be sent as a numeric string.
class ProfileReorderRequest {
  const ProfileReorderRequest(this.profileIds);

  final List<int> profileIds;

  Map<String, Object?> toJson() => {'profileIds': profileIds};

  /// Each id is a positive whole number, none twice.
  factory ProfileReorderRequest.fromBody(RequestBody body) {
    final rawIds = body.requireList<dynamic>('profileIds');
    final orderedIds = <int>[];
    for (var i = 0; i < rawIds.length; i++) {
      final parsed = int.tryParse(rawIds[i].toString());
      if (parsed == null || parsed < 1) {
        throw BadRequestError(
          field: 'profileIds[$i]',
          expected: 'positive integer',
          message: 'Every profileIds entry must be a positive integer',
        );
      }
      if (orderedIds.contains(parsed)) {
        throw BadRequestError(
          field: 'profileIds[$i]',
          expected: 'unique profile id',
          message: 'profileIds must not contain duplicates',
        );
      }
      orderedIds.add(parsed);
    }
    return ProfileReorderRequest(orderedIds);
  }
}

/// `AnalyticsApi.createSession`: an imaging session named by [name] or by
/// its imaging context. Only these four fields are taken, and at least one
/// must be sent; a sent name must not be blank.
class SessionCreateRequest {
  const SessionCreateRequest({
    this.name,
    this.profileId,
    this.targetId,
    this.sequenceId,
  });

  static const fields = {'name', 'profileId', 'targetId', 'sequenceId'};

  final String? name;
  final int? profileId;
  final int? targetId;
  final int? sequenceId;

  Map<String, Object?> toJson() => {
    'name': ?name,
    'profileId': ?profileId,
    'targetId': ?targetId,
    'sequenceId': ?sequenceId,
  };

  factory SessionCreateRequest.fromBody(RequestBody body) {
    final unknownFields = body.json.keys
        .where((key) => !fields.contains(key))
        .toList(growable: false);
    if (unknownFields.isNotEmpty) {
      throw BadRequestError(
        field: unknownFields.join(','),
        expected: 'one of: ${fields.join(', ')}',
        message: 'Unknown session field${unknownFields.length == 1 ? '' : 's'}',
      );
    }
    if (!body.json.keys.any(fields.contains)) {
      throw BadRequestError(
        field: 'body',
        expected: 'at least one of: ${fields.join(', ')}',
        message: 'A session must identify its name or imaging context',
      );
    }
    final name = body.optionalString('name')?.trim();
    if (body.has('name') && (name == null || name.isEmpty)) {
      throw BadRequestError(
        field: 'name',
        expected: 'non-blank string',
        message: 'Session name must not be blank',
      );
    }
    final profileId = body.optionalInt('profileId', min: 1);
    final targetId = body.optionalInt('targetId', min: 1);
    return SessionCreateRequest(
      name: name,
      profileId: profileId,
      targetId: targetId,
      sequenceId: body.optionalInt('sequenceId', min: 1),
    );
  }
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

  /// [name] is read only when [newName] is absent.
  factory SequenceDuplicateRequest.fromBody(RequestBody body) {
    final newName = body.optionalString('newName');
    return SequenceDuplicateRequest(
      newName: newName,
      name: newName == null ? body.optionalString('name') : null,
    );
  }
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

/// `DbReadApi.createObservationLog`: one visual or imaging observation, at the
/// ISO-8601 [timestamp].
class ObservationLogCreate {
  const ObservationLogCreate({
    required this.timestamp,
    required this.objectName,
    required this.ra,
    required this.dec,
    this.objectType,
    this.catalogId,
    this.altitude,
    this.azimuth,
    this.notes,
    this.rating,
    this.equipmentProfileId,
    this.seeingConditions,
    this.transparency,
    this.locationName,
    this.latitude,
    this.longitude,
  });

  final DateTime timestamp;
  final String objectName;
  final double ra;
  final double dec;
  final String? objectType;
  final String? catalogId;
  final double? altitude;
  final double? azimuth;
  final String? notes;
  final int? rating;
  final int? equipmentProfileId;
  final String? seeingConditions;
  final String? transparency;
  final String? locationName;
  final double? latitude;
  final double? longitude;

  Map<String, Object?> toJson() => {
    'timestamp': timestamp.toWireTime(),
    'objectName': objectName,
    'ra': ra,
    'dec': dec,
    'objectType': ?objectType,
    'catalogId': ?catalogId,
    'altitude': ?altitude,
    'azimuth': ?azimuth,
    'notes': ?notes,
    'rating': ?rating,
    'equipmentProfileId': ?equipmentProfileId,
    'seeingConditions': ?seeingConditions,
    'transparency': ?transparency,
    'locationName': ?locationName,
    'latitude': ?latitude,
    'longitude': ?longitude,
  };

  factory ObservationLogCreate.fromBody(RequestBody body) =>
      ObservationLogCreate(
        timestamp: _wireTimestamp(body.requireString('timestamp')),
        objectName: body.requireString('objectName', maxLength: 500),
        ra: body.requireDouble('ra', min: 0, max: 24),
        dec: body.requireDouble('dec', min: -90, max: 90),
        objectType: body.optionalString('objectType', maxLength: 100),
        catalogId: body.optionalString('catalogId', maxLength: 100),
        altitude: body.optionalDouble('altitude', min: -90, max: 90),
        azimuth: body.optionalDouble('azimuth', min: 0, max: 360),
        notes: body.optionalString('notes', allowEmpty: true),
        rating: body.optionalInt('rating', min: 1, max: 5),
        equipmentProfileId: body.optionalInt('equipmentProfileId', min: 1),
        seeingConditions: body.optionalString(
          'seeingConditions',
          maxLength: 100,
        ),
        transparency: body.optionalString('transparency', maxLength: 100),
        locationName: body.optionalString('locationName', maxLength: 500),
        latitude: body.optionalDouble('latitude', min: -90, max: 90),
        longitude: body.optionalDouble('longitude', min: -180, max: 180),
      );
}

/// `DbReadApi.createJournalNote`: a journal note on target [targetId]; no tags
/// or attachments when absent.
class JournalNoteCreate {
  const JournalNoteCreate({
    required this.targetId,
    this.sequenceRunId,
    required this.body,
    this.title,
    this.tags = const <String>[],
    this.attachments = const <String>[],
    this.sentiment,
  });

  final String targetId;
  final int? sequenceRunId;
  final String body;
  final String? title;
  final List<String> tags;
  final List<String> attachments;
  final String? sentiment;

  Map<String, Object?> toJson() => {
    'targetId': targetId,
    'sequenceRunId': ?sequenceRunId,
    'body': body,
    'title': ?title,
    'tags': tags,
    'attachments': attachments,
    'sentiment': ?sentiment,
  };

  factory JournalNoteCreate.fromBody(RequestBody body) => JournalNoteCreate(
    targetId: body.requireString('targetId', maxLength: 500),
    sequenceRunId: body.optionalInt('sequenceRunId', min: 1),
    body: body.requireString('body', allowEmpty: true, maxLength: 1000000),
    title: body.optionalString('title', maxLength: 1000),
    tags: body.optionalList<String>('tags') ?? const <String>[],
    attachments: body.optionalList<String>('attachments') ?? const <String>[],
    sentiment: body.optionalString('sentiment', maxLength: 20),
  );
}

/// `SequenceManagementApi.setTags`: the sequence's whole tag list.
class SequenceTagsUpdate {
  const SequenceTagsUpdate({required this.tags});

  final List<String> tags;

  Map<String, Object?> toJson() => {'tags': tags};

  factory SequenceTagsUpdate.fromBody(RequestBody body) =>
      SequenceTagsUpdate(tags: body.requireList<String>('tags'));
}

/// `SequenceManagementApi.reorderNodes`: the node ids in their new order.
class NodeOrderUpdate {
  const NodeOrderUpdate({required this.nodeIds});

  final List<String> nodeIds;

  Map<String, Object?> toJson() => {'nodeIds': nodeIds};

  factory NodeOrderUpdate.fromBody(RequestBody body) =>
      NodeOrderUpdate(nodeIds: body.requireList<String>('nodeIds'));
}

/// `CalibrationLibraryApi.match`: the light frame a library master is sought
/// for. Binning reads 1 when absent.
class CalibrationLibraryMatchRequest {
  const CalibrationLibraryMatchRequest({
    this.cameraId,
    this.gain,
    this.offset,
    required this.exposureSeconds,
    this.temperature,
    this.filter,
    this.binX = 1,
    this.binY = 1,
    this.opticalTrainId,
    this.sensorWidth,
    this.sensorHeight,
    this.readoutMode,
  });

  final String? cameraId;
  final int? gain;
  final int? offset;
  final double exposureSeconds;
  final double? temperature;
  final String? filter;
  final int binX;
  final int binY;
  final String? opticalTrainId;
  final int? sensorWidth;
  final int? sensorHeight;
  final String? readoutMode;

  Map<String, Object?> toJson() => {
    'cameraId': ?cameraId,
    'gain': ?gain,
    'offset': ?offset,
    'exposureSeconds': exposureSeconds,
    'temperature': ?temperature,
    'filter': ?filter,
    'binX': binX,
    'binY': binY,
    'opticalTrainId': ?opticalTrainId,
    'sensorWidth': ?sensorWidth,
    'sensorHeight': ?sensorHeight,
    'readoutMode': ?readoutMode,
  };

  factory CalibrationLibraryMatchRequest.fromBody(RequestBody body) =>
      CalibrationLibraryMatchRequest(
        cameraId: body.optionalString('cameraId'),
        gain: body.optionalInt('gain'),
        offset: body.optionalInt('offset'),
        exposureSeconds: body.requireDouble('exposureSeconds', min: 0),
        temperature: body.optionalDouble('temperature'),
        filter: body.optionalString('filter'),
        binX: body.optionalInt('binX', min: 1) ?? 1,
        binY: body.optionalInt('binY', min: 1) ?? 1,
        opticalTrainId: body.optionalString('opticalTrainId'),
        sensorWidth: body.optionalInt('sensorWidth', min: 1),
        sensorHeight: body.optionalInt('sensorHeight', min: 1),
        readoutMode: body.optionalString('readoutMode'),
      );
}

DateTime _wireTimestamp(String raw) =>
    tryParseWireTime(raw) ??
    (throw BadRequestError(
      field: 'timestamp',
      expected: 'ISO-8601 timestamp',
      message: 'timestamp must be a valid ISO-8601 timestamp',
    ));

/// The update channel a `UpdateApi` write names in its body, when the query
/// does not name one.
class UpdateChannelRequest {
  const UpdateChannelRequest({this.channel});

  final String? channel;

  Map<String, Object?> toJson() => {'channel': ?channel};

  factory UpdateChannelRequest.fromBody(RequestBody body) =>
      UpdateChannelRequest(channel: body.optionalString('channel'));
}
