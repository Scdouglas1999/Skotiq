import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:skotiq_remote_protocol/codec.dart';

import '../../../database/database.dart' as db;
import '../../../database/rows/equipment_profile_remote_mapping.dart';
import '../../network_backend.dart';
import '../../../database/stores/host_records.dart';
import '../../../utils/logging_service.dart';
import '../../../utils/resilient_poll_stream.dart';
import 'host_poll.dart';
import '../../../database/rows/link_rows.dart';

/// Every list here also changes on the host's mutation events, which refresh
/// it at once; the poll is the safety net.
const _recordsPollInterval = Duration(seconds: 30);

/// The saved targets, sequences, sessions, runs and equipment profiles of a
/// linked host, as the row types the local database yields.
final class RemoteHostRecords
    implements
        TargetLibrary,
        SequenceLibrary,
        SessionHistory,
        RunHistory,
        EquipmentProfileLibrary {
  RemoteHostRecords(
    this._host, {
    required HostImagingRecords records,
    required HostSequenceLibrary sequences,
  }) : _records = records,
       _sequences = sequences;

  final NetworkBackend _host;
  final HostImagingRecords _records;
  final HostSequenceLibrary _sequences;
  final _poll = HostPoll('host records');

  void dispose() => _poll.dispose();

  Stream<List<T>> _watch<T>(Future<List<T>> Function() fetch) =>
      _poll.watch(fetch, listEquals, interval: _recordsPollInterval);

  @override
  Stream<List<db.DbTarget>> watchAllTargets() => _watch(
    () async =>
        (await _fetchTargets())..sort((a, b) => a.name.compareTo(b.name)),
  );

  @override
  Stream<List<db.DbTarget>> watchFavoriteTargets() => watchAllTargets().map(
    (targets) => targets.where((target) => target.isFavorite).toList(),
  );

  @override
  Stream<List<db.DbSequence>> watchAllSequences() => _watch(() async {
    final rows = await _sequences.getSequenceList();
    return rows.map(_sequenceFromJson).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  });

  @override
  Stream<List<db.ImagingSession>> watchAllSessions() => _watch(() async {
    final sessions = await _records.getAllSessions();
    // Newest first, as locally: consumers read `.first` as the most recent.
    return sessions.map(imagingSessionFromWire).toList()
      ..sort((a, b) => b.startTime.compareTo(a.startTime));
  });

  @override
  Stream<List<db.SequenceRun>> watchAllRuns() => _watch(_fetchRuns);

  @override
  Stream<List<db.SequenceRun>> watchRunsForSequence(int sequenceId) =>
      _watch(() => _fetchRuns(sequenceId: sequenceId));

  @override
  Stream<List<db.DbEquipmentProfile>> watchAllProfiles() => _watch(() async {
    final profiles = await _host.getProfiles();
    return profiles.map(remoteProfileToDbRow).toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
  });

  @override
  Stream<db.DbEquipmentProfile?> watchActiveProfile() => _poll.watch(
    () async {
      final active = await _host.getActiveProfile();
      return active == null ? null : remoteProfileToDbRow(active);
    },
    (a, b) => a == b,
    interval: _recordsPollInterval,
  );

  @override
  Future<List<db.DbTarget>> getAllTargets() => _fetchTargets();

  @override
  Future<List<db.DbTarget>> searchTargets(String query) async =>
      targetsFromHostRows(await _records.searchTargets(query));

  @override
  Future<int> createTarget(db.TargetsCompanion target) =>
      _records.createTarget(_targetCreateJson(target));

  @override
  Future<int> countUntrackedTargets() => _records.countUntrackedTargets();

  @override
  Future<int> deleteUntrackedTargets() => _records.removeUntrackedTargets();

  @override
  Future<List<db.SequenceRun>> getAllRuns() => _fetchRuns();

  Future<List<db.DbTarget>> _fetchTargets() async =>
      targetsFromHostRows(await _records.getAllTargets());

  Future<List<db.SequenceRun>> _fetchRuns({int? sequenceId}) async {
    final runs = await fetchAllRemoteSequenceRuns(
      _records,
      sequenceId: sequenceId,
    );
    // Newest first, as locally: consumers read `.first` as the newest run.
    return runs.map(_runFromRemote).toList()
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  }
}

/// Polls the host's captured-image rows, newest capture first.
Stream<List<db.DbCapturedImage>> pollHostImageRows(HostImagingRecords host) =>
    resilientDistinctPoll(
      fetch: () async {
        final images = await host.getAllImageRows();
        return images.map(db.DbCapturedImage.fromJson).toList()
          ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
      },
      unchanged: listEquals,
      interval: _recordsPollInterval,
      onRetainedError: (error, stackTrace) {
        Log.warning(
          'Host poll for captured images failed; keeping the last value',
          source: 'HostPoll',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );

/// Fetches the complete host run history, following the paginated API until
/// every row reported by the host has been received. Keeping this helper
/// shared prevents reports and live history surfaces from quietly diverging
/// once an installation has accumulated more than one response page.
Future<List<RemoteSequenceRun>> fetchAllRemoteSequenceRuns(
  HostImagingRecords backend, {
  int? sequenceId,
}) async {
  const pageSize = 1000;
  final runs = <RemoteSequenceRun>[];
  var offset = 0;

  while (true) {
    final page = await backend.fetchSequenceRuns(
      sequenceId: sequenceId,
      limit: pageSize,
      offset: offset,
    );
    runs.addAll(page.items);
    offset += page.items.length;
    if (page.items.isEmpty || offset >= page.total) break;
  }

  return runs;
}

db.SequenceRun _runFromRemote(RemoteSequenceRun run) {
  return db.SequenceRun(
    id: run.id,
    sequenceId: run.sequenceId,
    sequenceName: run.sequenceName ?? 'Sequence',
    startedAt: run.startedAt,
    endedAt: run.endedAt,
    status: run.status,
    statsJson: run.statsJson ?? '{}',
    // The wire row does not carry the executed-sequence snapshot (it is not
    // exposed by /api/sequence-runs); the run-history surfaces that consume
    // this stream do not read it, so leaving it null is lossless for them.
    sequenceSnapshotJson: null,
  );
}

db.DbSequence _sequenceFromJson(Map<String, dynamic> json) {
  return db.DbSequence(
    id: json['id'] as int,
    name: json['name'] as String? ?? 'Untitled sequence',
    description: json['description'] as String?,
    rootNodeId: json['rootNodeId'] as String?,
    estimatedDurationMins: json['estimatedDurationMins'] as int? ?? 0,
    createdAt: requiredDate(json, 'createdAt', 'sequence'),
    updatedAt: requiredDate(json, 'updatedAt', 'sequence'),
    isTemplate: json['isTemplate'] as bool? ?? false,
    tagsJson: json['tagsJson'] as String? ?? '[]',
    isFavorite: json['isFavorite'] as bool? ?? false,
  );
}

/// The body of `POST /api/targets` for [target]: the fields it sets.
Map<String, dynamic> _targetCreateJson(db.TargetsCompanion target) {
  final json = <String, dynamic>{};
  void put(String key, Value<Object?> value) {
    if (value.present && value.value != null) json[key] = value.value;
  }

  put('name', target.name);
  put('ra', target.ra);
  put('dec', target.dec);
  put('catalogId', target.catalogId);
  put('objectType', target.objectType);
  put('constellation', target.constellation);
  put('magnitude', target.magnitude);
  put('sizeArcmin', target.sizeArcmin);
  put('positionAngle', target.positionAngle);
  put('minAltitude', target.minAltitude);
  put('notes', target.notes);
  put('isFavorite', target.isFavorite);
  put('priority', target.priority);
  return json;
}

/// The host's target rows as library rows, in the host's order. A row
/// without a numeric RA and Dec, or with a field of the wrong type, is left
/// out and logged: a coordinate made up for it would point a mount at
/// 0h/+0°, which a real target cannot be told apart from.
List<db.DbTarget> targetsFromHostRows(List<Map<String, dynamic>> rows) {
  final targets = <db.DbTarget>[];
  for (final row in rows) {
    try {
      targets.add(_targetFromJson(row));
    } on FormatException catch (e) {
      _skipHostTarget(e);
    } on TypeError catch (e) {
      _skipHostTarget(e);
    }
  }
  return targets;
}

void _skipHostTarget(Object error) => Log.warning(
  'Skipping a target from the imaging host: $error',
  source: 'RemoteHostRecords',
);

db.DbTarget _targetFromJson(Map<String, dynamic> json) {
  double coordinate(String key) {
    final value = json[key];
    if (value is num) return value.toDouble();
    throw FormatException(
      'Target ${json['id']} from the imaging host has no numeric "$key"',
    );
  }

  return db.DbTarget(
    id: (json['id'] as num).toInt(),
    name: json['name'] as String? ?? 'Untitled target',
    catalogId: json['catalogId'] as String?,
    objectType: json['objectType'] as String?,
    ra: coordinate('ra'),
    dec: coordinate('dec'),
    positionAngle: (json['positionAngle'] as num?)?.toDouble(),
    magnitude: (json['magnitude'] as num?)?.toDouble(),
    constellation: json['constellation'] as String?,
    sizeArcmin: (json['sizeArcmin'] as num?)?.toDouble(),
    minAltitude: (json['minAltitude'] as num?)?.toDouble() ?? 30.0,
    priority: (json['priority'] as num?)?.toInt() ?? 5,
    totalPlannedSubs: json['totalPlannedSubs'] as int? ?? 0,
    capturedSubs: json['capturedSubs'] as int? ?? 0,
    totalIntegrationSecs:
        (json['totalIntegrationSecs'] as num?)?.toDouble() ?? 0.0,
    goalIntegrationSecs:
        (json['goalIntegrationSecs'] as num?)?.toDouble() ?? 0.0,
    filterProgress: json['filterProgress'] as String?,
    notes: json['notes'] as String?,
    createdAt: requiredDate(json, 'createdAt', 'target'),
    updatedAt: requiredDate(json, 'updatedAt', 'target'),
    isFavorite: json['isFavorite'] as bool? ?? false,
  );
}
