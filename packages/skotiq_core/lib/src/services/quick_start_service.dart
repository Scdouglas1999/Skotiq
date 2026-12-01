import '../models/imaging/session_status.dart';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/database.dart' as db;
import '../models/sequence/sequence_run_status.dart';
import '../database/daos/equipment_profiles_dao.dart';
import '../database/daos/sequence_checkpoints_dao.dart';
import '../database/daos/sequences_dao.dart';
import '../database/daos/sessions_dao.dart';
import '../database/daos/targets_dao.dart';
import '../backend/skotiq_backend.dart';
import '../models/equipment/equipment_models.dart';
import '../providers/backend_provider.dart';
import '../providers/database_provider.dart';
import '../providers/session_provider.dart' show sequenceCheckpointsDaoProvider;
import '../utils/json_validation.dart';
import '../models/backend/backend_types.dart';
import '../utils/logging_service.dart';
import '../database/rows/imaging_session_status.dart';
import '../database/stores/host_records.dart';
import '../providers/host_role.dart';
part 'quick_start_service/quick_start_models.dart';
part 'quick_start_service/quick_start_providers.dart';

/// The rows the Continue Session prompt is built from.
abstract interface class QuickStartRecords {
  /// The [limit] newest sessions, newest first.
  Future<List<db.ImagingSession>> newestSessions(int limit);

  Future<db.DbTarget?> target(int id);

  Future<db.DbSequence?> sequence(int id);

  Future<String?> profileName(int id);

  /// The frame total planned in [sequenceId]'s stored checkpoint, or null
  /// when there is none.
  Future<int?> plannedFrames(int sequenceId);
}

/// [QuickStartRecords] in this process's database.
class LocalQuickStartRecords implements QuickStartRecords {
  LocalQuickStartRecords({
    required this.sessionsDao,
    required this.profilesDao,
    required this.targetsDao,
    required this.sequencesDao,
    required this.checkpointsDao,
  });

  final SessionsDao sessionsDao;
  final EquipmentProfilesDao profilesDao;
  final TargetsDao targetsDao;
  final SequencesDao sequencesDao;
  final SequenceCheckpointsDao checkpointsDao;

  @override
  Future<List<db.ImagingSession>> newestSessions(int limit) =>
      sessionsDao.getRecentSessions(limit: limit);

  @override
  Future<db.DbTarget?> target(int id) => targetsDao.getTargetById(id);

  @override
  Future<db.DbSequence?> sequence(int id) => sequencesDao.getSequenceById(id);

  @override
  Future<String?> profileName(int id) async =>
      (await profilesDao.getProfileById(id))?.name;

  @override
  Future<int?> plannedFrames(int sequenceId) async =>
      (await checkpointsDao.getCheckpoint(sequenceId))?.totalFrames;
}

/// [QuickStartRecords] of a linked host. The host does not serve its stored
/// checkpoints, so no plan total is known.
class HostQuickStartRecords implements QuickStartRecords {
  HostQuickStartRecords({
    required this.sessions,
    required this.targets,
    required this.sequences,
    required this.profiles,
  });

  final SessionHistory sessions;
  final TargetLibrary targets;
  final SequenceLibrary sequences;
  final EquipmentProfileLibrary profiles;

  @override
  Future<List<db.ImagingSession>> newestSessions(int limit) async =>
      (await sessions.watchAllSessions().first).take(limit).toList();

  @override
  Future<db.DbTarget?> target(int id) async =>
      (await targets.getAllTargets()).where((t) => t.id == id).firstOrNull;

  @override
  Future<db.DbSequence?> sequence(int id) async =>
      (await sequences.watchAllSequences().first)
          .where((s) => s.id == id)
          .firstOrNull;

  @override
  Future<String?> profileName(int id) async =>
      (await profiles.watchAllProfiles().first)
          .where((p) => p.id == id)
          .firstOrNull
          ?.name;

  @override
  Future<int?> plannedFrames(int sequenceId) async => null;
}

/// The Continue Session prompt's context: the newest run in [records], when
/// it can be continued (see [continueSessionCandidate]); null otherwise.
Future<QuickStartContext?> loadQuickStartContext(
  QuickStartRecords records, {
  required DateTime now,
}) async {
  final session = continueSessionCandidate(
    await records.newestSessions(10),
    now: now,
  );
  if (session == null) {
    Log.info(
      'QuickStartService: the newest run is not one to continue',
      source: 'QuickStartService',
    );
    return null;
  }
  Log.info(
    'QuickStartService: offering session ${session.id} '
    '(${session.status}) from ${session.startTime}',
    source: 'QuickStartService',
  );
  final profileId = session.profileId;
  final targetId = session.targetId;
  final sequenceId = session.sequenceId;
  final results = await Future.wait<Object?>([
    profileId == null
        ? Future<String?>.value()
        : records.profileName(profileId),
    targetId == null ? Future<db.DbTarget?>.value() : records.target(targetId),
    sequenceId == null
        ? Future<db.DbSequence?>.value()
        : records.sequence(sequenceId),
    sequenceId == null
        ? Future<int?>.value()
        : records.plannedFrames(sequenceId),
  ]);
  return quickStartContextOf(
    session,
    profileName: results[0] as String?,
    target: results[1] as db.DbTarget?,
    sequence: results[2] as db.DbSequence?,
    plannedFrames: results[3] as int?,
  );
}

/// The Continue Session context of [session] and the rows it names.
///
/// The stored checkpoint is the sequence's and can belong to an earlier run
/// of it, so it supplies only the plan's total ([plannedFrames]); the frames
/// this session took are its own. A session's exposure count is frames taken,
/// never the plan: as a total it reads as a finished run.
QuickStartContext quickStartContextOf(
  db.ImagingSession session, {
  String? profileName,
  db.DbTarget? target,
  db.DbSequence? sequence,
  int? plannedFrames,
}) {
  final completedFrames = session.successfulExposures;
  return QuickStartContext(
    sessionId: session.id,
    sessionName: session.name,
    profileId: session.profileId,
    profileName: profileName,
    targetId: session.targetId,
    targetName: target?.name,
    targetRa: target?.ra,
    targetDec: target?.dec,
    sequenceId: session.sequenceId,
    sequenceName: sequence?.name,
    completedFrames: completedFrames,
    totalFrames: switch (plannedFrames) {
      final planned? when planned >= completedFrames => planned,
      _ => 0,
    },
    lastSessionDate: session.endTime ?? session.startTime,
    equipmentSnapshot: _equipmentSnapshotOf(session),
    totalIntegrationHours: session.totalIntegrationSecs / 3600.0,
    stoppedByOperator: isOperatorStoppedSessionStatus(session.status),
  );
}

EquipmentSnapshot? _equipmentSnapshotOf(db.ImagingSession session) {
  final json = session.equipmentSnapshot;
  if (json == null || json.isEmpty) return null;
  try {
    return EquipmentSnapshot.fromJsonString(json);
  } catch (e) {
    Log.warning(
      'QuickStartService: Failed to parse equipment snapshot: $e',
      source: 'QuickStartService',
      error: e,
    );
    return null;
  }
}

/// The equipment settings in use now, as a session records them.
EquipmentSnapshot captureEquipmentSnapshot({
  required CameraStateSnapshot cameraState,
  required FilterWheelState filterWheelState,
  required FocuserState focuserState,
  double? exposureTime,
}) {
  // Binning reads "NxM", or "N" for the same both ways.
  int? binX;
  int? binY;
  if (cameraState.binning != null && cameraState.binning!.isNotEmpty) {
    final binningParts = cameraState.binning!.split('x');
    if (binningParts.length == 2) {
      binX = int.tryParse(binningParts[0]);
      binY = int.tryParse(binningParts[1]);
    } else if (binningParts.length == 1) {
      final bin = int.tryParse(binningParts[0]);
      binX = bin;
      binY = bin;
    }
  }

  return EquipmentSnapshot(
    // The set-point is only a setting in use while the cooler runs; a run
    // at ambient has no temperature to restore.
    coolerTargetTemp: cameraState.isCooling ? cameraState.targetTemp : null,
    cameraGain: cameraState.gain,
    cameraOffset: cameraState.offset,
    cameraBinX: binX,
    cameraBinY: binY,
    filterPosition: filterWheelState.currentPosition,
    filterName: filterWheelState.currentFilterName,
    focuserPosition: focuserState.position,
    exposureTime: exposureTime,
    capturedAt: DateTime.now(),
  );
}

/// Whether a session with this status can be continued: one the app died
/// under, or one the operator stopped keeping its resume point.
bool isContinuableSessionStatus(String status) =>
    switch (SequenceRunStatus.tryParse(status)) {
      SequenceRunStatus.interrupted ||
      SequenceRunStatus.stoppedResumable => true,
      _ => false,
    };

/// Whether a session with this status was stopped by the operator with its
/// resume point kept.
bool isOperatorStoppedSessionStatus(String status) =>
    SequenceRunStatus.tryParse(status) == SequenceRunStatus.stoppedResumable;

/// How long a run stays on offer after it ended.
const Duration kContinueSessionMaxAge = Duration(days: 7);

/// How long a run that captured nothing stays on offer: the night it ran.
const Duration kContinueEmptySessionMaxAge = Duration(hours: 18);

/// The run the Continue Session prompt offers, from [sessionsNewestFirst].
///
/// Only the newest run: a later run supersedes every earlier one, so an
/// interrupted test run from days ago is never offered over last night's,
/// and nothing is offered while a run is in progress. It is offered when it
/// can be continued (interrupted, or stopped with its resume point kept) and
/// ended within [kContinueSessionMaxAge] ([kContinueEmptySessionMaxAge] when
/// it captured nothing); a run that finished or whose resume point was
/// discarded is not.
db.ImagingSession? continueSessionCandidate(
  List<db.ImagingSession> sessionsNewestFirst, {
  required DateTime now,
}) {
  db.ImagingSession? latest;
  for (final session in sessionsNewestFirst) {
    if (latest == null || session.startTime.isAfter(latest.startTime)) {
      latest = session;
    }
  }
  // A run in progress supersedes every earlier one, and is not a run to
  // continue.
  if (latest == null || latest.sessionStatus == SessionStatus.active) {
    return null;
  }
  if (!isContinuableSessionStatus(latest.status)) return null;
  final endedAt = latest.endTime ?? latest.startTime;
  if (now.difference(endedAt) > kContinueSessionMaxAge) return null;
  // A run that captured nothing has only its setup to offer, which is worth
  // it the same night and stale after that.
  final captured =
      latest.successfulExposures > 0 || latest.totalIntegrationSecs > 0;
  if (!captured && now.difference(endedAt) > kContinueEmptySessionMaxAge) {
    return null;
  }
  return latest;
}
