import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../backend/skotiq_backend.dart';
import '../database/daos/images_dao.dart';
import '../database/daos/sessions_dao.dart';
import '../database/daos/stacked_results_dao.dart';
import '../models/calibration/dark_library_match_tolerances.dart';
import '../models/imaging/live_stacking_models.dart';
import '../models/imaging/stack_and_share_models.dart';
import '../utils/async_scope.dart';
import '../utils/logging_service.dart';
import 'calibration/calibration_selection.dart';
import 'calibration_service.dart' show CalibrationSettings;
import 'dark_library_service.dart';
import 'darkroom_autopilot/darkroom_seam.dart'
    show DarkroomCancelledOutcome, nativeErrorPayload;
import 'darkroom_build_service.dart';
import 'frame_header.dart';
import 'stack_light_selector.dart';
import 'stacking_engine_seam.dart';
part 'stack_and_share_service/stack_results.dart';
part 'stack_and_share_service/rejection_reasons.dart';
part 'stack_and_share_service/stack_frame_io.dart';
part 'stack_and_share_service/stack_run_helpers.dart';

/// Stack & Share: one session's selected lights built into one master by the
/// Darkroom master build, as a preset of it, then stretched, saved and kept
/// for the share card.
///
/// The preset is the build's own integration (PixInsight's defaults:
/// registration onto the reference, additive-with-scaling normalization,
/// star-signal weights, rejection chosen by the number of subs) and its
/// default processing options, so a session stacks the same way here as in
/// the Darkroom. The lights and the reference are the [StackLightSelector]'s;
/// each light is calibrated with the dark the dark library matches to it and
/// the Settings master flat and bias, the lights sharing a dark forming one
/// group of the build. A color sensor's lights are demosaiced by the
/// pattern their own header names.
///
/// The build is cancelable: once [run]'s `cancelled` turns true the native
/// build is asked to stop and the run ends with
/// [StackAndShareCanceledException], saving nothing. Its registered subs are
/// spooled in a working folder that is removed when the run ends.
class StackAndShareService {
  /// [host] is the backend the service was built for; a run stops once it is
  /// stale. The other collaborators are asked for when the run needs them, so
  /// a run follows the Drift instance, calibration settings and build service
  /// in use at that step.
  StackAndShareService({
    required AsyncScope<SkotiqBackend> host,
    required LoggingService logger,
    required StackLightSelector Function() selector,
    required DarkLibraryService Function() darkLibrary,
    required ImagesDao Function() imagesDao,
    required SessionsDao Function() sessionsDao,
    required StackedResultsDao Function() resultsDao,
    required CalibrationSettings Function() calibrationSettings,
    required DarkLibraryMatchTolerances Function() darkMatchTolerances,
    required DarkroomBuildService Function() darkroom,
    required Future<Directory> Function() workingFolder,
    required Future<void> Function(String runId) cancelBuild,
    Stream<double> Function()? registeredFraction,
    FrameHeaderReader readHeader = readFrameHeader,
    StackingEngineSeam engine = const BridgeStackingEngineSeam(),
    StackResultPreviewPersister? persistPreview,
    Duration cancelPoll = const Duration(milliseconds: 250),
  }) : _host = host,
       _logger = logger,
       _selectorOf = selector,
       _darkLibraryOf = darkLibrary,
       _imagesDaoOf = imagesDao,
       _sessionsDaoOf = sessionsDao,
       _resultsDaoOf = resultsDao,
       _calibrationSettings = calibrationSettings,
       _darkMatchTolerances = darkMatchTolerances,
       _darkroomOf = darkroom,
       _workingFolder = workingFolder,
       _cancelBuild = cancelBuild,
       _registeredFraction = registeredFraction,
       _readHeader = readHeader,
       _engine = engine,
       _persistPreview = persistPreview,
       _cancelPoll = cancelPoll;

  final AsyncScope<SkotiqBackend> _host;
  final LoggingService _logger;
  final StackLightSelector Function() _selectorOf;
  final DarkLibraryService Function() _darkLibraryOf;
  final ImagesDao Function() _imagesDaoOf;
  final SessionsDao Function() _sessionsDaoOf;
  final StackedResultsDao Function() _resultsDaoOf;
  final CalibrationSettings Function() _calibrationSettings;
  final DarkLibraryMatchTolerances Function() _darkMatchTolerances;
  final DarkroomBuildService Function() _darkroomOf;
  final Future<Directory> Function() _workingFolder;
  final Future<void> Function(String runId) _cancelBuild;

  /// The share of the subs the build has registered, as it reports it.
  final Stream<double> Function()? _registeredFraction;
  final FrameHeaderReader _readHeader;
  final Duration _cancelPoll;

  // One run at a time in this process: a second would spool a second set of
  // registered subs beside the first.
  static Object? _processRunOwner;

  /// Reads the built master back and stretches it for display.
  final StackingEngineSeam _engine;

  /// Production persists a lossless preview for every completed result. Tests
  /// that exercise only orchestration may omit this seam.
  final StackResultPreviewPersister? _persistPreview;

  /// The integrated u16 result of the most recent successful run, or null if
  /// no run has completed (or the last run failed). The provider layer reads
  /// this to feed the FITS save and the share-card renderer.
  StackedRawResult? get lastRawResult => _lastRawResult;
  StackedRawResult? _lastRawResult;

  /// The auto-stretched RGBA display buffer of the most recent successful run,
  /// or null when the last run did not stretch or has not completed.
  StackedRgbaResult? get lastRgbaResult => _lastRgbaResult;
  StackedRgbaResult? _lastRgbaResult;

  void _ensureSameHost() {
    if (_host.isCurrent) return;
    throw StateError(
      'The imaging host changed while Stack & Share was running. The outgoing '
      'run was stopped and its result was discarded; start it again on the '
      'current host.',
    );
  }

  static bool _neverCancelled() => false;

  /// Run Stack & Share for [sessionId] under [config].
  ///
  /// [onProgress] is called at every phase and as the build works through
  /// the subs. When [cancelled] turns true the build is stopped and the run
  /// ends with [StackAndShareCanceledException], saving nothing.
  Future<StackAndShareResult> run({
    required int sessionId,
    required StackAndShareConfig config,
    void Function(StackAndShareProgress)? onProgress,
    bool Function() cancelled = _neverCancelled,
  }) async {
    _ensureSameHost();
    if (_processRunOwner != null) {
      throw const LiveStackBusyException(
        'Another Stack-and-Share run is already preparing or stacking',
      );
    }
    final darkroom = _darkroomOf();
    if (darkroom.isRunning) {
      throw const LiveStackBusyException(
        'A Darkroom master build is running. Stack & Share builds with the '
        'same engine; start it again when that build has finished.',
      );
    }
    _refuseUnbuildableConfig(config);

    // Capture every collaborator used after the first await while the
    // providers behind them are still current.
    final selector = _selectorOf();
    final sessionsDao = _sessionsDaoOf();
    final resultsDao = _resultsDaoOf();

    final runOwner = Object();
    _processRunOwner = runOwner;

    void emit(StackAndShareProgress progress) {
      _ensureSameHost();
      onProgress?.call(progress);
    }

    var progress = const StackAndShareProgress(
      phase: StackAndSharePhase.selectingLights,
    );
    int? incompleteResultId;
    Directory? folder;
    StreamSubscription<double>? framesDone;
    Timer? cancelWatch;

    try {
      _lastRawResult = null;
      _lastRgbaResult = null;
      emit(progress);

      final selection = await selector.selectForSession(
        sessionId: sessionId,
        config: config,
      );
      _ensureSameHost();
      final referencePath = selection.referencePath;
      if (referencePath == null) {
        // The selector throws NoLightsToStackException for an empty
        // selection, so a missing reference is an invariant violation.
        throw StateError(
          'Stack selection for session $sessionId returned no reference frame',
        );
      }
      final framesTotal = selection.selected.length;
      progress = progress.copyWith(framesTotal: framesTotal);

      final session = await sessionsDao.getSessionById(sessionId);
      _ensureSameHost();
      final targetId = session?.targetId;

      await _refuseContradictedSensorMode(config, referencePath);
      _ensureSameHost();

      if (config.applyCalibration) {
        progress = progress.copyWith(phase: StackAndSharePhase.calibrating);
        emit(progress);
      }
      final groups = await _calibrationGroups(
        selection,
        config.applyCalibration ? _buildCalibrationContext() : null,
      );
      _ensureSameHost();
      final referenceCalibration = groups.firstWhere(
        (g) => (g['lights'] as List).any(
          (l) => (l as Map)['path'] == referencePath,
        ),
      )['calibration'];

      final root = await _workingFolder();
      folder = Directory(
        p.join(
          root.path,
          'stack-and-share-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await folder.create(recursive: true);
      await darkroom.checkWorkingSpace(
        folder,
        referencePath: referencePath,
        lightsPerFilter: {'': framesTotal},
      );
      _ensureSameHost();

      if (cancelled()) throw const StackAndShareCanceledException();
      progress = progress.copyWith(
        phase: StackAndSharePhase.stacking,
        framesProcessed: 0,
        currentFile: referencePath,
      );
      emit(progress);
      framesDone = _registeredFraction?.call().listen((fraction) {
        if (!_host.isCurrent) return;
        progress = progress.copyWith(
          framesProcessed: (fraction * framesTotal).round().clamp(
            0,
            framesTotal,
          ),
        );
        onProgress?.call(progress);
      });

      final runId = 'stack-and-share-${DateTime.now().microsecondsSinceEpoch}';
      var cancelSent = false;
      cancelWatch = Timer.periodic(_cancelPoll, (_) {
        if (cancelSent || !cancelled()) return;
        cancelSent = true;
        unawaited(
          _cancelBuild(runId).catchError((Object error) {
            _logger.warning(
              'Stack & Share could not ask the build to stop: $error',
              source: 'StackAndShareService',
            );
          }),
        );
      });
      final masterPath = p.join(folder.path, 'master.fits');
      final Map<String, dynamic> reply;
      try {
        reply = await darkroom.operation(
          DarkroomNativeOp.build,
          DarkroomBuildService.masterBuildRequest(
            runId: runId,
            target: selection.targetName ?? 'Session $sessionId',
            filter: null,
            gridReference: {
              'path': referencePath,
              'calibration': referenceCalibration,
            },
            normalizationReference: {
              'path': referencePath,
              'calibration': referenceCalibration,
            },
            groups: groups,
            minOverlap: darkroomMinOverlap,
            maxEccentricity: darkroomMaxEccentricity,
            processing: const DarkroomProcessingOptions(),
            masterFitsPath: masterPath,
          ),
        );
      } catch (e) {
        if (DarkroomCancelledOutcome.tryDecode(e) != null) {
          throw const StackAndShareCanceledException();
        }
        if (_host.isStale) rethrow;
        throw _noFrameIntegrated(e, framesTotal) ?? e;
      } finally {
        cancelWatch.cancel();
        await framesDone?.cancel();
        framesDone = null;
      }
      _ensureSameHost();
      if (cancelled()) throw const StackAndShareCanceledException();

      final built = _BuiltMaster.of(reply, selection);
      if (selection.selected.length > 1 && built.framesStacked <= 1) {
        throw StackAndShareAllFramesRejectedException(
          framesRejected: built.rejectionReasons.values.fold(
            0,
            (a, b) => a + b,
          ),
          framesTotal: framesTotal,
          dominantReason: _dominantReason(built.rejectionReasons),
        );
      }

      final stacked = await _readMaster(masterPath);
      _ensureSameHost();
      final channels = stacked.channels;
      final isColor = channels == 3;
      _lastRawResult = stacked;

      if (config.autoStretch) {
        progress = progress
            .copyWith(
              phase: StackAndSharePhase.stretching,
              framesProcessed: framesTotal,
            )
            .clearCurrentFile();
        emit(progress);
        _lastRgbaResult = StackedRgbaResult(
          width: stacked.width,
          height: stacked.height,
          rgba: _engine.autoStretch(
            width: stacked.width,
            height: stacked.height,
            data: stacked.data,
            channels: channels,
          ),
        );
      }

      final avgHfr = await _averageIntegratedHfr(
        sessionId: sessionId,
        imageIds: built.integratedImageIds,
      );
      _ensureSameHost();
      final integrationSecs = _integratedIntegrationSecs(
        selection,
        built.integratedImageIds,
      );
      final result = StackAndShareResult(
        sessionId: sessionId,
        targetId: targetId,
        targetName: selection.targetName,
        width: stacked.width,
        height: stacked.height,
        framesStacked: built.framesStacked,
        framesAttempted: framesTotal,
        integrationSecs: integrationSecs,
        avgAlignmentResidual: built.avgResidual,
        avgHfr: avgHfr,
        filter: _singleFilter(selection, isColor: isColor),
        isColor: isColor,
        channels: channels,
        createdAt: DateTime.now(),
        stats: LiveStackingStats(
          stackedFrameCount: built.framesStacked,
          totalFramesAttempted: framesTotal,
          rejectedAlignmentFailures: framesTotal - built.framesStacked,
          avgMatchedPairs: built.avgStarsMatched,
          avgAlignmentResidual: built.avgResidual,
          totalSigmaRejectedPixels: built.rejectedSamples,
          totalIntegrationSecs: integrationSecs,
        ),
      );

      final id = await resultsDao.insertResult(result);
      incompleteResultId = id;
      _ensureSameHost();
      var persisted = result.copyWith(id: id);

      // Metadata alone is not a saved result: persist a lossless display
      // preview before declaring the run complete, so history survives the
      // provider releasing the buffers and process restarts.
      final persistPreview = _persistPreview;
      if (persistPreview != null) {
        progress = progress
            .copyWith(phase: StackAndSharePhase.exporting)
            .clearCurrentFile();
        emit(progress);
        final previewRgba =
            _lastRgbaResult?.rgba ??
            _engine.autoStretch(
              width: stacked.width,
              height: stacked.height,
              data: stacked.data,
              channels: channels,
            );
        final previewPath = await persistPreview(
          result: persisted,
          rgba: previewRgba,
        );
        _ensureSameHost();
        persisted = persisted.copyWith(exportedImagePath: previewPath);
      }

      emit(
        progress
            .copyWith(
              phase: StackAndSharePhase.complete,
              framesProcessed: framesTotal,
            )
            .clearCurrentFile(),
      );
      incompleteResultId = null;

      final framesRejected = framesTotal - built.framesStacked;
      _logger.info(
        'Stack-and-Share complete for session $sessionId: '
        '${built.framesStacked}/$framesTotal frames stacked, '
        '$framesRejected rejected'
        '${framesRejected > 0 ? ' (${_dominantReason(built.rejectionReasons)})' : ''}'
        ', ${persisted.integrationSecs.toStringAsFixed(0)}s integration, '
        '${built.rejection} rejection (result id $id)',
        source: 'StackAndShareService',
      );
      return persisted;
    } catch (e, st) {
      _lastRawResult = null;
      _lastRgbaResult = null;
      final resultId = incompleteResultId;
      if (resultId != null) {
        try {
          await resultsDao.deleteResult(resultId);
        } catch (cleanupError, cleanupStack) {
          _logger.error(
            'Failed to remove incomplete stacked result $resultId: '
            '$cleanupError',
            source: 'StackAndShareService',
            fields: {'stackTrace': cleanupStack.toString()},
          );
        }
      }
      if (_host.isCurrent) {
        emit(
          progress.copyWith(phase: StackAndSharePhase.error).clearCurrentFile(),
        );
      }
      if (e is StackAndShareCanceledException) {
        _logger.info(
          'Stack-and-Share for session $sessionId was canceled; nothing was '
          'saved',
          source: 'StackAndShareService',
        );
      } else {
        _logger.error(
          'Stack-and-Share failed for session $sessionId: $e',
          source: 'StackAndShareService',
          fields: {'stackTrace': st.toString()},
        );
      }
      rethrow;
    } finally {
      cancelWatch?.cancel();
      await framesDone?.cancel();
      final working = folder;
      if (working != null) {
        try {
          if (await working.exists()) await working.delete(recursive: true);
        } catch (cleanupError) {
          _logger.warning(
            'Stack & Share left its working folder ${working.path}: '
            '$cleanupError',
            source: 'StackAndShareService',
          );
        }
      }
      if (identical(_processRunOwner, runOwner)) {
        _processRunOwner = null;
      }
    }
  }
}

/// A Stack & Share run that stopped because it was asked to; it saved
/// nothing.
class StackAndShareCanceledException implements Exception {
  const StackAndShareCanceledException();

  @override
  String toString() => 'Stack & Share was canceled; nothing was saved.';
}
