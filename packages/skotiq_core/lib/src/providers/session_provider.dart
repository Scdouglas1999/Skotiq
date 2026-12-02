import '../models/imaging/session_status.dart';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:equatable/equatable.dart';

import 'clock_provider.dart';
import '../backend/frame_capture_metadata.dart';
import 'database_provider.dart';
import 'equipment/camera_state_provider.dart';
import 'equipment/filter_wheel_state_provider.dart';
import 'equipment/focuser_state_provider.dart';
import 'imaging_provider.dart'
    show exposureSettingsProvider, sessionImagesProvider;
import '../services/local_imaging_records.dart';
import '../services/quick_start_service.dart' show captureEquipmentSnapshot;
import '../services/session_service.dart';
import '../database/daos/sequence_checkpoints_dao.dart';
import 'logging_service_provider.dart';
import '../backend/roles/host_data/imaging_records.dart';
import '../services/device_service/device_ports.dart' show AutofocusingFlag;

class SessionState extends Equatable {
  final bool isActive;

  /// Session start time (Unix timestamp ms)
  final DateTime? startTime;

  final String? targetName;
  final double? targetRa;
  final double? targetDec;

  /// Exposure tracking
  final int totalExposures;
  final int completedExposures;
  final int failedExposures;

  /// Frames that captured successfully but were rejected by quality grading.
  /// These are NOT failures (the exposure completed) and they do NOT count
  /// toward [totalIntegrationSecs] — rejected sky time is wasted, not progress.
  final int rejectedExposures;

  /// Accepted integration time. Only frames that passed quality grading
  /// (or were recorded without a reject signal) contribute here, so the
  /// multi-night project integration budget never counts auto-rejected
  /// subs as completed sky time.
  final double totalIntegrationSecs;

  /// Current state flags
  final String? currentFilter;
  final bool isCapturing;
  final bool isAutofocusing;

  /// Session quality metrics (running averages)
  final double? avgHfr;
  final double? avgGuidingRmsRa;
  final double? avgGuidingRmsDec;

  /// Database session ID (for persisting statistics)
  final int? dbSessionId;

  const SessionState({
    this.isActive = false,
    this.startTime,
    this.targetName,
    this.targetRa,
    this.targetDec,
    this.totalExposures = 0,
    this.completedExposures = 0,
    this.failedExposures = 0,
    this.rejectedExposures = 0,
    this.totalIntegrationSecs = 0.0,
    this.currentFilter,
    this.isCapturing = false,
    this.isAutofocusing = false,
    this.avgHfr,
    this.avgGuidingRmsRa,
    this.avgGuidingRmsDec,
    this.dbSessionId,
  });

  SessionState copyWith({
    bool? isActive,
    DateTime? startTime,
    String? targetName,
    double? targetRa,
    double? targetDec,
    int? totalExposures,
    int? completedExposures,
    int? failedExposures,
    int? rejectedExposures,
    double? totalIntegrationSecs,
    String? currentFilter,
    bool? isCapturing,
    bool? isAutofocusing,
    double? avgHfr,
    double? avgGuidingRmsRa,
    double? avgGuidingRmsDec,
    int? dbSessionId,
  }) {
    return SessionState(
      isActive: isActive ?? this.isActive,
      startTime: startTime ?? this.startTime,
      targetName: targetName ?? this.targetName,
      targetRa: targetRa ?? this.targetRa,
      targetDec: targetDec ?? this.targetDec,
      totalExposures: totalExposures ?? this.totalExposures,
      completedExposures: completedExposures ?? this.completedExposures,
      failedExposures: failedExposures ?? this.failedExposures,
      rejectedExposures: rejectedExposures ?? this.rejectedExposures,
      totalIntegrationSecs: totalIntegrationSecs ?? this.totalIntegrationSecs,
      currentFilter: currentFilter ?? this.currentFilter,
      isCapturing: isCapturing ?? this.isCapturing,
      isAutofocusing: isAutofocusing ?? this.isAutofocusing,
      avgHfr: avgHfr ?? this.avgHfr,
      avgGuidingRmsRa: avgGuidingRmsRa ?? this.avgGuidingRmsRa,
      avgGuidingRmsDec: avgGuidingRmsDec ?? this.avgGuidingRmsDec,
      dbSessionId: dbSessionId ?? this.dbSessionId,
    );
  }

  /// How long the session has run at [now].
  Duration? elapsedAt(DateTime now) {
    if (startTime == null) return null;
    return now.difference(startTime!);
  }

  /// Frames that count: captured and neither rejected nor excluded.
  int get acceptedExposures =>
      math.max(0, completedExposures - rejectedExposures);

  /// Captures that produced nothing usable: failed captures plus rejected or
  /// excluded frames.
  int get unusableExposures => failedExposures + rejectedExposures;

  /// Accepted frames over every capture attempt.
  double get successRate {
    final attempts = completedExposures + failedExposures;
    if (attempts == 0) return 1.0;
    return acceptedExposures / attempts;
  }

  @override
  List<Object?> get props => [
    isActive,
    startTime,
    targetName,
    targetRa,
    targetDec,
    totalExposures,
    completedExposures,
    failedExposures,
    rejectedExposures,
    totalIntegrationSecs,
    currentFilter,
    isCapturing,
    isAutofocusing,
    avgHfr,
    avgGuidingRmsRa,
    avgGuidingRmsDec,
    dbSessionId,
  ];
}

class SessionStateNotifier extends StateNotifier<SessionState>
    implements AutofocusingFlag {
  final Ref _ref;
  int _autofocusCount = 0;

  /// Per-frame guide RMS (total) over the session's frames, from the frame
  /// watch: the sum and the number of frames that had guide samples.
  double _guideRmsSum = 0;
  int _guideRmsFrames = 0;

  /// The accepted light frames the HFR average is over.
  int _hfrFrames = 0;

  SessionStateNotifier(this._ref) : super(const SessionState());

  /// Show the imaging host's session on a linked client, which runs no session
  /// of its own while it watches the host's run.
  void mirrorHostSession(SessionState hostState) {
    state = hostState;
  }

  /// Start a new imaging session.
  ///
  /// [profileId] and [sequenceId] are persisted on the imaging_sessions row.
  Future<void> startSession({
    String? targetName,
    double? targetRa,
    double? targetDec,
    int? targetId,
    int? profileId,
    int? sequenceId,
  }) async {
    final sessionService = _ref.read(sessionServiceProvider);
    final dbId = await sessionService.startSession(
      name: targetName,
      targetId: targetId,
      profileId: profileId,
      sequenceId: sequenceId,
    );
    if (dbId <= 0) {
      throw StateError('SessionService returned invalid session id: $dbId');
    }

    await _recordEquipmentSnapshot(dbId);

    _autofocusCount = 0;
    _guideRmsSum = 0;
    _guideRmsFrames = 0;
    _hfrFrames = 0;

    state = SessionState(
      isActive: true,
      startTime: DateTime.now(),
      targetName: targetName,
      targetRa: targetRa,
      targetDec: targetDec,
      dbSessionId: dbId,
    );
    // endSession leaves the previous run on the in-memory strip on purpose.
    // This session has taken nothing yet, so the strip starts empty. The rows
    // stay in the database.
    _ref.read(sessionImagesProvider.notifier).clearSession();
  }

  /// Refresh the restore preset from the last saved exposure. Per-frame rows
  /// remain the history of mixed-filter and mixed-exposure sessions.
  Future<void> recordCaptureEquipmentSnapshot(
    int sessionId,
    FrameCapture capture,
  ) => _recordEquipmentSnapshot(sessionId, capture: capture);

  Future<void> _recordEquipmentSnapshot(
    int sessionId, {
    FrameCapture? capture,
  }) async {
    try {
      final exposure = _ref.read(exposureSettingsProvider);
      final live = captureEquipmentSnapshot(
        cameraState: _ref.read(cameraStateProvider),
        filterWheelState: _ref.read(filterWheelStateProvider),
        focuserState: _ref.read(focuserStateProvider),
        exposureTime: capture?.exposureSecs ?? exposure.exposureTime,
      );
      // Saved-frame metadata is sampled by the capture itself. Live telemetry
      // can still describe the manual preset or the next exposure.
      final snapshot = live.copyWith(
        cameraGain: capture?.gain ?? live.cameraGain ?? exposure.gain,
        cameraOffset: capture?.offset ?? live.cameraOffset ?? exposure.offset,
        cameraBinX: capture?.binX ?? live.cameraBinX ?? exposure.binningX,
        cameraBinY: capture?.binY ?? live.cameraBinY ?? exposure.binningY,
        focuserPosition: capture?.focuserPosition,
      );
      if (_ref.read(imagingRecordsProvider)
          case final ImagingBookkeeping host) {
        await host.updateEquipmentSnapshot(sessionId, snapshot.toJsonString());
      }
    } catch (e) {
      _ref
          .read(loggingServiceProvider)
          .warning(
            'Could not record the equipment snapshot for session $sessionId: '
            '$e — Continue Session will not be able to restore its camera '
            'settings',
            source: 'SessionState',
          );
    }
  }

  Future<void> endSession({
    SessionStatus status = SessionStatus.completed,
  }) async {
    if (!state.isActive || state.dbSessionId == null) return;

    final sessionService = _ref.read(sessionServiceProvider);

    await _updateSessionServiceStats();

    await sessionService.endSession(status: status);

    _autofocusCount = 0;
    _guideRmsSum = 0;
    _guideRmsFrames = 0;
    _hfrFrames = 0;
    state = const SessionState();
  }

  Future<void> abortSession() async {
    await endSession(status: SessionStatus.aborted);
  }

  Future<void> recoverSession(SessionRecoveryInfo recoveryInfo) async {
    if (recoveryInfo.sessionId <= 0) {
      throw StateError(
        'Cannot recover session with invalid id ${recoveryInfo.sessionId}',
      );
    }
    final sessionService = _ref.read(sessionServiceProvider);
    await sessionService.recoverSession(recoveryInfo.sessionId);

    state = SessionState(
      isActive: true,
      startTime: recoveryInfo.startTime,
      targetName: recoveryInfo.targetName,
      dbSessionId: recoveryInfo.sessionId,
      completedExposures: recoveryInfo.stats.completedExposures,
      failedExposures: recoveryInfo.stats.failedExposures,
      totalIntegrationSecs: recoveryInfo.stats.totalIntegrationSecs,
      avgHfr: recoveryInfo.stats.avgHfr,
      avgGuidingRmsDec: recoveryInfo.stats.avgGuidingRms,
    );

    _autofocusCount = recoveryInfo.stats.autofocusCount;
    // The recovered average stands in for one frame until new frames
    // report their own.
    final recoveredRms = recoveryInfo.stats.avgGuidingRms;
    if (recoveredRms == null) {
      _guideRmsSum = 0;
      _guideRmsFrames = 0;
    } else {
      _guideRmsSum = recoveredRms;
      _guideRmsFrames = 1;
    }
    _hfrFrames = recoveryInfo.stats.completedExposures;
  }

  void setTarget({required String name, double? ra, double? dec}) {
    state = state.copyWith(targetName: name, targetRa: ra, targetDec: dec);
  }

  /// Record a completed exposure.
  ///
  /// [accepted] reflects whether the frame passed quality grading. An accepted
  /// frame advances the integration budget ([totalIntegrationSecs]) that the
  /// multi-night project tracker sums; a rejected frame does NOT — its sky
  /// time is wasted, not progress, so it is tallied in [rejectedExposures]
  /// instead. The exposure still completed either way, so [completedExposures]
  /// increments in both cases (the capture itself succeeded). A calibration
  /// frame ([light] false) counts as a capture only: integration is light
  /// frames, as the session rebuild counts it.
  ///
  /// HFR is averaged only over accepted frames so the session's quality
  /// metric is not skewed by subs we have already thrown away. That rule is
  /// the app-wide definition of `avgHfr`, not a local choice: [SessionState.avgHfr] is
  /// checkpointed onto `imaging_sessions.avg_hfr`, and `/api/sessions`,
  /// `/api/sessions/<id>`, `/api/sessions/<id>/stats` and the session export
  /// all ship that one column. A night whose every light was rejected has no
  /// accepted sample, so `avgHfr` is null everywhere — the endpoint that used
  /// to recompute its own mean over the rejected rows made that one night
  /// report null on three surfaces and 2.46 on the fourth. The all-lights mean
  /// is a different question and travels under its own name
  /// (`avgHfrAllLights`).
  void recordExposureComplete({
    required double exposureTime,
    double? hfr,
    bool accepted = true,
    bool light = true,
  }) {
    if (!light) {
      state = state.copyWith(completedExposures: state.completedExposures + 1);
      _updateSessionServiceStats();
      return;
    }
    if (!accepted) {
      // Wasted sky time: count the capture, but keep it out of the integration
      // budget and out of the running HFR average.
      state = state.copyWith(
        completedExposures: state.completedExposures + 1,
        rejectedExposures: state.rejectedExposures + 1,
      );
      _updateSessionServiceStats();
      return;
    }

    // Update running average HFR over accepted frames only.
    double? newAvgHfr = state.avgHfr;
    if (hfr != null) {
      if (state.avgHfr == null) {
        newAvgHfr = hfr;
      } else {
        newAvgHfr = (state.avgHfr! * _hfrFrames + hfr) / (_hfrFrames + 1);
      }
    }
    _hfrFrames++;

    state = state.copyWith(
      completedExposures: state.completedExposures + 1,
      totalIntegrationSecs: state.totalIntegrationSecs + exposureTime,
      avgHfr: newAvgHfr,
    );

    _updateSessionServiceStats();
  }

  /// Take a frame already recorded as accepted out of the accepted set: the
  /// frame watch found it off target or obstructed after the grader passed
  /// it. Its time leaves the integration total.
  void excludeAcceptedFrame({required double exposureTime}) {
    if (state.acceptedExposures <= 0) return;
    if (_hfrFrames > 0) _hfrFrames--;
    state = state.copyWith(
      rejectedExposures: state.rejectedExposures + 1,
      totalIntegrationSecs: math.max(
        0.0,
        state.totalIntegrationSecs - exposureTime,
      ),
    );
    _updateSessionServiceStats();
  }

  /// Add one frame's guide RMS (total) to the session average.
  void recordFrameGuidingRms(double rmsTotal) {
    if (!rmsTotal.isFinite || rmsTotal < 0) return;
    _guideRmsSum += rmsTotal;
    _guideRmsFrames++;
    _updateSessionServiceStats();
  }

  void recordExposureFailed() {
    state = state.copyWith(failedExposures: state.failedExposures + 1);

    _updateSessionServiceStats();
  }

  void incrementAutofocusCount() {
    _autofocusCount++;
    _updateSessionServiceStats();
  }

  /// Update target coordinates when the sequencer switches targets mid-sequence
  void updateTargetCoordinates({required double ra, required double dec}) {
    state = state.copyWith(targetRa: ra, targetDec: dec);
  }

  void setTotalExposures(int total) {
    state = state.copyWith(totalExposures: total);
  }

  void setCapturing(bool isCapturing) {
    state = state.copyWith(isCapturing: isCapturing);
  }

  @override
  void setAutofocusing(bool isAutofocusing) {
    state = state.copyWith(isAutofocusing: isAutofocusing);
  }

  void setFilter(String? filter) {
    state = state.copyWith(currentFilter: filter);
  }

  void updateGuidingRms(double rmsRa, double rmsDec) {
    state = state.copyWith(avgGuidingRmsRa: rmsRa, avgGuidingRmsDec: rmsDec);
  }

  Future<void> _updateSessionServiceStats() async {
    final snapshot = state;
    if (!snapshot.isActive || snapshot.dbSessionId == null) return;

    final sessionService = _ref.read(sessionServiceProvider);

    // The mean of the frames' guide RMS when the frame watch reported any,
    // else the combined RMS of both axes.
    double? combinedGuidingRms;
    if (_guideRmsFrames > 0) {
      combinedGuidingRms = _guideRmsSum / _guideRmsFrames;
    } else if (snapshot.avgGuidingRmsRa != null &&
        snapshot.avgGuidingRmsDec != null) {
      combinedGuidingRms = math.sqrt(
        snapshot.avgGuidingRmsRa! * snapshot.avgGuidingRmsRa! +
            snapshot.avgGuidingRmsDec! * snapshot.avgGuidingRmsDec!,
      );
    }

    // The row's successful count is the accepted frames and its failed count
    // every capture that produced nothing usable, so successful + failed is
    // every capture the session made.
    final stats = SessionStats(
      completedExposures: snapshot.acceptedExposures,
      failedExposures: snapshot.unusableExposures,
      totalIntegrationSecs: snapshot.totalIntegrationSecs,
      avgHfr: snapshot.avgHfr,
      avgGuidingRms: combinedGuidingRms,
      autofocusCount: _autofocusCount,
      lastUpdated: DateTime.now(),
    );

    await sessionService.updateSessionProgress(stats);
  }
}

/// DAO provider for sequence checkpoints (optional, for sequence integration)
final sequenceCheckpointsDaoProvider = Provider<SequenceCheckpointsDao>((ref) {
  return ref.watch(databaseProvider).sequenceCheckpointsDao;
});

final sessionServiceProvider = Provider<SessionService>((ref) {
  // Why: inject the active clock so session-start/end timestamps stamped
  // by SessionService honor the user's TZ override
  final clock = ref.watch(clockProvider);
  final service = SessionService(
    records: ref.watch(imagingRecordsProvider),
    checkpointsDao: ref.watch(sequenceCheckpointsDaoProvider),
    logger: ref.watch(loggingServiceProvider),
    nowProvider: clock.now,
  );

  ref.onDispose(() => service.dispose());

  return service;
});

/// Session state provider for tracking active imaging sessions
final sessionStateProvider =
    StateNotifierProvider<SessionStateNotifier, SessionState>((ref) {
      return SessionStateNotifier(ref);
    });

/// Provider for session duration as a formatted string
final sessionDurationProvider = Provider<String>((ref) {
  final session = ref.watch(sessionStateProvider);
  final duration = session.elapsedAt(ref.watch(clockProvider).instant);
  if (duration == null) return '--:--:--';

  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60);

  return '${hours.toString().padLeft(2, '0')}:'
      '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}';
});

/// Provider for incomplete sessions that can be recovered
final incompleteSessionsProvider = FutureProvider<List<SessionRecoveryInfo>>((
  ref,
) async {
  final sessionService = ref.watch(sessionServiceProvider);
  return await sessionService.findIncompleteSessionsForRecovery();
});
