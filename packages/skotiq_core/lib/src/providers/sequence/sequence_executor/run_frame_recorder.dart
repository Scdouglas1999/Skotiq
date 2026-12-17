import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../backend_provider.dart';
import '../../../backend/frame_capture_metadata.dart';
import '../../../backend/remote_host.dart';
import '../../../backend/skotiq_backend.dart';
import '../../../models/backend/host_mutation_event.dart';
import '../../host_mutation_event_provider.dart';
import '../../database_provider.dart' show campaignsDaoProvider;
import '../../../database/rows/frame_row.dart';
import '../../../models/forensics/frame_forensics.dart';
import '../../../models/imaging/frame_grade.dart';
import '../../../models/imaging/gain_kind.dart';
import '../../../models/imaging/imaging_models.dart';
import '../../../services/capture_preview_loader.dart';
import '../../../services/frame_quality_score.dart';
import '../../../services/frame_registrar.dart';
import '../../../utils/logging_service.dart';
import '../../dark_library_provider.dart' show darkLibraryServiceProvider;
import '../../database_provider.dart' show imagesDaoProvider;
import '../../equipment_provider.dart';
import '../../forensics_provider.dart';
import '../../frame_record_updates.dart';
import '../../imaging_provider.dart';
import '../../sequence_stats_provider.dart';
import '../../session_provider.dart';
import '../../thumbnail_sidecar_provider.dart';
import '../sequence_progress.dart' show sequenceProgressProvider;
import '../../../backend/bridge_events.dart'
    show FrameCaptureMetadata, SequencerEvent_FrameRejected;
import '../../../backend/sequencer_run_events.dart';
import '../../../models/sequence/run_frame_assessment.dart';
import '../../sequence_provider.dart' show currentSequenceProvider;
import 'frame_attribution.dart';
import 'run_frame_science.dart';
import 'run_stats_ledger.dart';
import 'run_target_binding.dart';
import '../../capture_preview_loader_provider.dart';
import '../../science/science_processing_service_provider.dart';

/// Everything a run records about a frame it captured: the run-stats frame
/// counters, the `captured_images` row, the imaging-session counters, the
/// campaign credit and the live preview.
///
/// Counting rule. `FrameAccepted` / `FrameRejected` are the only events every
/// producer emits for a saved frame (native synthesizes `ExposureCompleted`
/// only for TakeExposure nodes whose frame index advances, never for Smart
/// Exposure), so the counters move on the grader's verdict. The verdict is
/// held by frame index until that frame's `ExposureCompleted`, which then adds
/// nothing; a frame that completes with no verdict was never graded (no save
/// path) and is counted on completion instead. Verdicts are dropped when a new
/// node starts, since frame indices restart per node.
class RunFrameRecorder {
  RunFrameRecorder({
    required Ref ref,
    required SkotiqBackend backend,
    required RunStatsLedger stats,
    required RunTargetBinding targets,
    required LoggingService Function() logger,
    required bool Function() isDisposed,
  }) : _ref = ref,
       _backend = backend,
       _stats = stats,
       _targets = targets,
       _loggerFn = logger,
       _isDisposed = isDisposed;

  final Ref _ref;
  final SkotiqBackend _backend;
  final RunStatsLedger _stats;
  final RunTargetBinding _targets;
  final LoggingService Function() _loggerFn;
  final bool Function() _isDisposed;
  LoggingService get _logger => _loggerFn();

  /// Light frames' hand-off to the per-frame science pipeline.
  late final RunFrameScience _science = RunFrameScience(logger: _loggerFn);

  /// Verdicts already counted, by frame index, awaiting their
  /// `ExposureCompleted`.
  final Map<int, ({bool accepted, FrameCaptureMetadata capture})> _graded =
      <int, ({bool accepted, FrameCaptureMetadata capture})>{};

  /// Frame persistence still in flight.
  final Set<Future<void>> _inFlight = <Future<void>>{};

  /// How each recent graded frame was counted, by the path it was saved at,
  /// so the frame watch's later exclusion moves it out of the bucket it was
  /// counted in. Bounded: an assessment arrives within a frame or two.
  final Map<String, _CountedFrame> _countedByPath = <String, _CountedFrame>{};
  static const int _countedFramesKept = 64;

  /// The persistence futures in flight, for tests waiting on quiescence.
  List<Future<void>> get inFlightRegistrations => List.of(_inFlight);

  /// Forget held verdicts: a new run, or a new node whose frame 1 must not
  /// meet an aborted burst's verdict.
  void clearVerdicts() => _graded.clear();

  /// Count a graded frame, show it, and hold its verdict for its
  /// `ExposureCompleted`. The exposure credited is the one the camera
  /// reported, the value the FITS header and the row are written from.
  void recordGraded(FrameVerdict event) {
    final capture = event.capture;
    final exposureSecs = capture.exposureSecs;
    final bucket = recordRunFrame(
      exposureSecs: exposureSecs,
      accepted: event.accepted,
    );
    // The saved file travels with the preview so the background solve and the
    // star overlay can find it. A Smart Exposure frame never gets an
    // `ExposureCompleted`, so the verdict is where it goes on screen.
    final path = event.filePath;
    if (path != null && path.isNotEmpty) {
      _countedByPath.remove(path);
      _countedByPath[path] = _CountedFrame(
        target: bucket.target,
        filter: bucket.filter,
        exposureSecs: exposureSecs,
        accepted: event.accepted,
      );
      while (_countedByPath.length > _countedFramesKept) {
        _countedByPath.remove(_countedByPath.keys.first);
      }
    }
    showPreview(
      previewSettingsFor(capture, exposureSecs),
      filePath: path == null || path.isEmpty ? null : path,
    );
    _graded[event.frame] = (accepted: event.accepted, capture: capture);
  }

  /// Consume the held verdict for [frame]; false when the frame was never
  /// graded and still needs counting.
  bool takeVerdict(int frame) => _graded.remove(frame) != null;

  /// Count one frame into the run's per-target, per-filter vitals; returns
  /// the target and filter it was counted under.
  ({String target, String filter}) recordRunFrame({
    required double exposureSecs,
    required bool accepted,
  }) {
    final resolvedFilter = activeFilter();
    final bucket = (
      target: _activeTargetName(),
      filter: (resolvedFilter != null && resolvedFilter.isNotEmpty)
          ? resolvedFilter
          : 'Unknown',
    );
    _stats.update((stats) {
      stats.recordFrame(
        target: bucket.target,
        filter: bucket.filter,
        exposureSecs: exposureSecs,
        accepted: accepted,
      );
    });
    return bucket;
  }

  /// Apply the frame watch's assessment of a saved frame: an excluded frame
  /// that was counted as accepted moves to the rejected count in the run
  /// stats and the session (its time stops counting as integration), the
  /// frame's guide RMS joins the session average, and the frame's row gets
  /// its solve, sky background, guide RMS and exclusion. The row update waits
  /// for the row's own insert; a frame with no row is logged, never dropped
  /// silently.
  void recordAssessment(FrameAssessment event) {
    final path = event.savePath;
    if (path == null || path.isEmpty) {
      _logger.warning(
        'Frame assessment arrived without a save path; its solve, guide RMS '
        'and exclusion were not recorded.',
        source: 'SequenceExecutor',
      );
      return;
    }

    final session = _ref.read(sessionStateProvider.notifier);
    final exclusion = event.isExcluded ? event.exclusionReason : null;
    if (exclusion != null) {
      final counted = _countedByPath.remove(path);
      if (counted != null && counted.accepted) {
        _stats.update(
          (stats) => stats.reclassifyAsRejected(
            target: counted.target,
            filter: counted.filter,
            exposureSecs: counted.exposureSecs,
          ),
        );
        session.excludeAcceptedFrame(exposureTime: counted.exposureSecs);
      }
    }
    final rms = event.guideRmsTotal;
    if (rms != null) session.recordFrameGuidingRms(rms);

    // Captured before the await: the update outlives the handler.
    final logger = _logger;
    final dao = _ref.read(imagesDaoProvider);
    final tracker = _ref.read(frameRegistrationTrackerProvider);
    final guidePixelScale = _ref
        .read(guiderStateProvider)
        .pixelScaleArcsecPerPixel;
    final update = () async {
      try {
        await tracker.settled(path);
        // A frame moved to the reject folder by an earlier assessment is
        // recorded at its new path.
        final movedTo = event.movedTo;
        final row =
            await dao.getLatestImageByFilePath(path) ??
            (movedTo == null || movedTo.isEmpty
                ? null
                : await dao.getLatestImageByFilePath(movedTo));
        if (row == null) {
          logger.warning(
            'Frame assessment for $path matched no recorded frame; its solve, '
            'guide RMS and exclusion were not saved.',
            source: 'SequenceExecutor',
          );
          return;
        }
        final ra = event.solvedRaDeg;
        final dec = event.solvedDecDeg;
        final scale = event.solvedPixelScale;
        if (event.plateSolved && ra != null && dec != null && scale != null) {
          await writeFrameSolveToRow(
            dao,
            path,
            raDegrees: ra,
            decDegrees: dec,
            rotationDegrees: event.solvedRotationDeg ?? 0.0,
            pixelScaleArcsec: scale,
          );
        }
        await dao.applyFrameAssessment(
          row.id,
          background: event.backgroundAdu,
          guidingRmsRa: event.guideRmsRa,
          guidingRmsDec: event.guideRmsDec,
          guidingRmsTotal: rms,
          pierSide: event.pierSide,
          exclusionReason: exclusion,
        );
        if (rms != null && guidePixelScale != null) {
          await dao.recordGuidePixelScale(row.id, guidePixelScale);
        }
        // The host moved the excluded frame and its thumbnail into the
        // reject folder.
        if (movedTo != null && movedTo.isNotEmpty && row.filePath != movedTo) {
          await dao.updateImageFilePath(row.id, movedTo);
          await dao.setThumbnailPath(row.id, '$movedTo.thumb.jpg');
        }
        _notifyPersistedFrame(row.id, HostMutationAction.updated);
        if (exclusion != null && !_isDisposed()) {
          _ref
              .read(sessionImagesProvider.notifier)
              .removeImage(row.id.toString());
        }
      } catch (e) {
        logger.warning(
          'Could not record the frame assessment of $path: $e',
          source: 'SequenceExecutor',
        );
      } finally {
        _science.assessed(path, event);
      }
    }();
    _inFlight.add(update);
    unawaited(update.whenComplete(() => _inFlight.remove(update)));
  }

  /// The filter the run is exposing through: the Change Filter instruction's
  /// name, else the wheel's. One resolution for the row and the stats, so a
  /// frame never gets two recorded filters.
  String? activeFilter() =>
      _ref.read(sequenceProgressProvider).currentFilter ??
      _ref.read(filterWheelStateProvider).currentFilterName;

  /// The target being imaged, for the stats breakdown: the name a target
  /// event gave, else the executing node's enclosing target, else the
  /// sequence's own name.
  String _activeTargetName() {
    final progress = _ref.read(sequenceProgressProvider);
    final fromEvent = progress.currentTarget;
    if (fromEvent != null && fromEvent.isNotEmpty) return fromEvent;

    final sequence = _ref.read(currentSequenceProvider);
    final nodeId = progress.currentNodeId;
    if (sequence != null && nodeId != null) {
      final name = enclosingTargetHeader(sequence, nodeId)?.targetName;
      if (name != null && name.isNotEmpty) return name;
    }
    return sequence?.name ?? 'Sequence';
  }

  /// The settings stamped on a frame's preview: the capture record of a
  /// graded frame, else (a frame with no saved file, so no grader) the
  /// producing node's configuration; never literals.
  ExposureSettings previewSettingsFor(
    FrameCaptureMetadata? capture,
    double durationSecs,
  ) {
    final filter = activeFilter();
    if (capture != null) {
      return ExposureSettings(
        exposureTime: capture.exposureSecs,
        gain: capture.gain ?? 0,
        offset: capture.offset ?? 0,
        binningX: capture.binX,
        binningY: capture.binY,
        filter: filter,
        frameType:
            FrameType.fromImageType(capture.frameType) ?? FrameType.light,
      );
    }
    final sequence = _ref.read(currentSequenceProvider);
    final nodeId = _ref.read(sequenceProgressProvider).currentNodeId;
    final attribution = (sequence == null || nodeId == null)
        ? const FrameAttribution()
        : resolveFrameAttribution(sequence, nodeId, currentFilter: filter);
    return ExposureSettings(
      exposureTime: attribution.exposureSecs ?? durationSecs,
      gain: attribution.gain ?? 0,
      offset: attribution.offset ?? 0,
      binningX: attribution.binX,
      binningY: attribution.binY,
      filter: filter,
      frameType: attribution.frameType,
    );
  }

  /// Fetch the camera's last image and publish it as the live preview.
  /// Fire-and-forget: a failed preview never affects the run.
  void showPreview(ExposureSettings settings, {String? filePath}) {
    Future(() async {
      try {
        final cameraDeviceId = _ref.read(cameraStateProvider).deviceId;
        if (cameraDeviceId == null || cameraDeviceId.isEmpty) {
          _logger.debug(
            'No camera device ID available, skipping image fetch',
            source: 'SequenceExecutor',
          );
          return;
        }
        final capturedImage = await _backend.cameraGetLastImage(cameraDeviceId);
        if (capturedImage == null) {
          _logger.debug(
            'No image data available from camera',
            source: 'SequenceExecutor',
          );
          return;
        }
        final imageData = capturedImageDataFromResult(
          capturedImage: capturedImage,
          capturedAt: DateTime.now(),
          settings: settings,
          filePath: filePath,
          starsCounted: true,
        );
        _ref
            .read(capturePreviewPublisherProvider)
            .publish(imageData, cameraDeviceId);
      } catch (e) {
        _logger.warning(
          'Failed to fetch sequence image for display: $e',
          source: 'SequenceExecutor',
        );
      }
    });
  }

  void _notifyPersistedFrame(int rowId, String action) {
    if (_isDisposed() || _backend.hostPlace.isLinked) return;
    _ref
        .read(hostMutationEventHubProvider)
        .publishRemoteOnly(
          entityType: HostMutationEntity.capturedImage,
          action: action,
          entityId: rowId.toString(),
        );
  }

  /// Write [event]'s frame as a `captured_images` row tagged with its
  /// producing node, advance the session counters, and hand a light frame to
  /// the science pipeline (see [RunFrameScience]). Fire-and-forget;
  /// failures are logged and never block the run. A frame with no producing
  /// node (a wizard capture) has nothing to hang a row off and is skipped.
  void register(FrameVerdict event, {required FrameGrade grade}) {
    final isAccepted = event.accepted;
    final nodeId = event.nodeId;
    if (nodeId.isEmpty) return;
    final hfr = event.hfr;
    final eccentricity = event.eccentricity;
    final starCount = event.starCount;
    // HFR and star count only (the event carries no background or noise);
    // NaN, stored as NULL, when the frame reported neither.
    final rawQualityScore = computeFrameQualityScore(
      hfr: hfr,
      starCount: starCount,
    );
    final qualityScore = rawQualityScore.isNaN ? null : rawQualityScore;
    // The capture truth the FITS header was written from, so the row and the
    // file agree about the same exposure.
    final capture = event.capture;
    // An empty path keeps the "no thumbnail yet" tile rather than dropping the
    // row.
    final filePath = event.filePath ?? '';
    final rejectionReason = event.reason;
    final filter = activeFilter();
    final runIdString = _ref.read(currentRunIdProvider)?.toString();
    // No open session row means a NULL column, not a dangling id.
    final dbSessionId = _ref.read(sessionStateProvider).dbSessionId;
    final sessionId = (dbSessionId != null && dbSessionId > 0)
        ? dbSessionId
        : null;
    final dao = _ref.read(imagesDaoProvider);
    final sidecarService = _ref.read(thumbnailSidecarServiceProvider);

    // Resolved now, from the tree as it was when the frame was produced. The
    // target id is a `targets.id` resolved here, never the event's own
    // `target_id` (a node id). In the capture record a null gain or offset is
    // a camera without that control.
    final loadedSequence = _ref.read(currentSequenceProvider);
    final attribution = loadedSequence == null
        ? const FrameAttribution()
        : resolveFrameAttribution(
            loadedSequence,
            nodeId,
            currentFilter: filter,
          );
    final targetId =
        attribution.targetId ??
        (loadedSequence == null
            ? null
            : _targets.targetIdFor(loadedSequence, nodeId));
    // The shutter time the camera reported, bounded natively against the
    // commanded duration.
    final exposureSecs = capture.exposureSecs;

    // The frame is on disk whether or not the insert below succeeds, so the
    // session counters move now. A rejected frame counts as a capture but not
    // toward integration or the HFR average (recordExposureComplete's rule).
    final frameType = _recordedFrameType(capture.frameType, attribution);
    _ref
        .read(sessionStateProvider.notifier)
        .recordExposureComplete(
          exposureTime: exposureSecs,
          hfr: hfr,
          accepted: isAccepted,
          light: frameType == FrameType.light,
        );

    // Captured before the await: the insert outlives the handler, and reading
    // a provider from a disposed container throws.
    final logger = _logger;
    final row = FrameRow(
      filePath: filePath,
      frameType: frameType,
      exposureDuration: exposureSecs,
      capturedAt: DateTime.now(),
      sessionId: sessionId,
      targetId: targetId,
      gain: capture.gain,
      gainKind: capture.gainIsIso ? GainKind.iso : GainKind.gain,
      offset: capture.offset,
      binX: capture.binX,
      binY: capture.binY,
      filter: filter,
      sensorTemp: capture.sensorTempC,
      coolerPower: capture.coolerPowerPercent,
      hfr: hfr,
      starCount: starCount,
      qualityScore: qualityScore,
      eccentricity: eccentricity,
      mountRa: capture.mountRaHours,
      mountDec: capture.mountDecDegrees,
      mountAltitude: capture.mountAltitudeDeg,
      mountAzimuth: capture.mountAzimuthDeg,
      pierSide: capture.pierSide,
      focuserPosition: capture.focuserPosition,
      focuserTemp: capture.focuserTemperatureC,
      rotatorAngle: capture.rotatorAngleDeg,
      guidingRmsRa: capture.guideRmsRaPx,
      guidingRmsDec: capture.guideRmsDecPx,
      guidingRmsTotal: capture.guideRmsTotalPx,
      isAccepted: isAccepted,
      rejectionReason: rejectionReason,
      producingNodeId: nodeId,
      producingRunId: runIdString,
      runtimeGrade: grade,
    );
    final registrar = FrameRegistrar.joinsDarkLibrary(frameType)
        ? FrameRegistrar(
            darkLibrary: _ref.read(darkLibraryServiceProvider),
            logger: logger,
          )
        : null;
    // A linked client has no access to the host's files, and the host keeps
    // the frame's records: the host processes its own frames.
    final rigIsHere = !_ref.read(isRemoteModeProvider);
    final scienceAssessment =
        rigIsHere && RunFrameScience.appliesTo(frameType, filePath)
        ? _science.expectAssessment(filePath, exposureSecs)
        : null;
    final science = scienceAssessment == null
        ? null
        : _ref.read(scienceProcessingServiceProvider);
    final rejection = switch (event.event) {
      final SequencerEvent_FrameRejected rejected when rigIsHere => rejected,
      _ => null,
    };
    final forensics = rejection == null
        ? null
        : _ref.read(forensicsServiceProvider);
    final runId = _ref.read(currentRunIdProvider);
    final snapshotWrite = sessionId == null
        ? Future<void>.value()
        : _ref
              .read(sessionStateProvider.notifier)
              .recordCaptureEquipmentSnapshot(
                sessionId,
                FrameCapture(
                  exposureSecs: exposureSecs,
                  gain: capture.gain,
                  offset: capture.offset,
                  binX: capture.binX,
                  binY: capture.binY,
                  focuserPosition: capture.focuserPosition,
                ),
              );
    final registration = () async {
      try {
        await snapshotWrite;
        final rowId = await dao.insertFrame(row, logger: logger);
        _notifyPersistedFrame(rowId, HostMutationAction.created);
        if (forensics != null && rejection != null) {
          try {
            await forensics.recordRejection(
              capturedImageId: rowId,
              sessionId: sessionId?.toString(),
              sequenceRunId: runId,
              nodeId: nodeId,
              frameIndex: rejection.frame,
              totalFrames: rejection.total,
              rejectPath: rejection.rejectPath,
              reason: rejection.reason,
              causeLabel: rejection.likelyCauseLabel,
              evidence: rejection.evidence,
              environment: ForensicEnvironment(
                skyBrightnessMag: rejection.skyBrightnessAtCapture,
                cloudCoverPercent: rejection.cloudCoverAtCapture,
                windKph: rejection.windAtCapture,
                guideRmsArcsec: rejection.guideRmsAtCapture,
                sensorTempC: rejection.sensorTempAtCapture,
              ),
              hfr: hfr,
              eccentricity: eccentricity,
              starCount: starCount,
            );
          } catch (e) {
            logger.warning(
              'Could not record why frame $rowId was rejected: $e',
              source: 'SequenceExecutor',
            );
          }
        }
        // The row is kept whatever happens to its sidecar: a missing one is
        // written on the next thumbnail read.
        if (filePath.isNotEmpty && isAccepted) {
          sidecarService.scheduleSidecarWrite(
            imageId: rowId,
            fitsPath: filePath,
            imagesDao: dao,
          );
        }
        if (science != null && scienceAssessment != null) {
          unawaited(
            _science.queue(
              science: science,
              assessment: scienceAssessment,
              filePath: filePath,
              capturedImageId: rowId,
              sessionId: sessionId,
            ),
          );
        }
        await registrar?.fileCalibrationFrame(row, source: 'SequenceExecutor');
        // The live "recent frames" list shows the row as persisted. Accepted
        // frames only: that strip has no way to mark a reject.
        if (isAccepted && !_isDisposed()) {
          try {
            final stored = await dao.getImageById(rowId);
            if (stored != null && !_isDisposed()) {
              _ref
                  .read(sessionImagesProvider.notifier)
                  .addImage(capturedImageFromDbRow(stored));
            }
          } catch (e) {
            logger.warning(
              'Registered sequence frame $rowId but could not add it to the '
              'live session list: $e',
              source: 'SequenceExecutor',
            );
          }
        }
        // Credit an accepted frame with a target and filter to its durable
        // campaign counter. Bookkeeping only: it never feeds the scheduler's
        // goal checks or the frame's attribution.
        if (isAccepted &&
            targetId != null &&
            filter != null &&
            filter.isNotEmpty) {
          if (_isDisposed()) return;
          try {
            await _ref
                .read(campaignsDaoProvider)
                .recordAccepted(
                  targetId: targetId,
                  filter: filter,
                  capturedAt: DateTime.now(),
                );
          } catch (e) {
            logger.warning(
              'Phase B: failed to credit campaign for target '
              '$targetId filter $filter: $e',
              source: 'SequenceExecutor',
            );
          }
        }
      } catch (e) {
        logger.warning(
          'Thumbnail: failed to register sequence frame for '
          'node $nodeId (${grade.recordName}): $e',
          source: 'SequenceExecutor',
        );
      }
    }();
    _inFlight.add(registration);
    _ref.read(frameRegistrationTrackerProvider).track(filePath, registration);
    unawaited(registration.whenComplete(() => _inFlight.remove(registration)));
  }
}

/// The bucket a graded frame was counted in.
class _CountedFrame {
  const _CountedFrame({
    required this.target,
    required this.filter,
    required this.exposureSecs,
    required this.accepted,
  });

  final String target;
  final String filter;
  final double exposureSecs;
  final bool accepted;
}

/// The type of a frame the executor reported: what its capture record says
/// (the `IMAGETYP` spelling), else the producing node's.
FrameType _recordedFrameType(String? captured, FrameAttribution attribution) =>
    (captured == null ? null : FrameType.fromImageType(captured)) ??
    attribution.frameType;
