// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

part of '../flat_wizard_provider.dart';

/// The capture lifecycle for [FlatWizardNotifier].
extension FlatWizardRun on FlatWizardNotifier {
  /// Run the flats of the current mode: for each filter, find the exposure,
  /// capture and save the frames, and record the flat history.
  ///
  /// A second start while a run holds the wizard is ignored. A frame counts
  /// only once its FITS file is written, and history is recorded only for a
  /// filter with saved frames. The final status stays until the next start.
  Future<void> runCapture() async {
    if (_captureActive) {
      Log.warning(
        'FlatWizard: runCapture ignored — a run is already active',
        source: 'FlatWizardNotifier',
      );
      return;
    }
    final host = ref.read(linkedHostFlatWizardProvider);
    if (host != null) {
      if (_startPromptReserved) return;
      await _startLinkedRun(host);
      return;
    }
    final conflict = startBlockReason;
    if (conflict != null) {
      setErrorMessage(conflict);
      return;
    }
    _running = true;
    final cancelToken = FlatCancelToken();
    _cancelToken = cancelToken;
    FlatPanelSession? panelSession;
    var leaveCoverClosed = false;

    try {
      // The folder, the light and the camera are set for the whole run. Edits
      // to the tuning settings apply from the next filter (owner rule:
      // mid-run edits take effect); a filter keeps the values it started with
      // for all of its frames and its flat history row.
      final runSettings = state.globalSettings;
      final backend = ref.read(backendProvider);
      final hostFiles = ref.read(linkedHostFilesProvider);
      final cameraState = ref.read(cameraStateProvider);
      final calibrationAttempts =
          ref.read(appSettingsProvider).valueOrNull?.flatCalibrationAttempts ??
          20;
      final flatService = _flatService(runSettings);
      final db = ref.read(databaseProvider);
      final activeProfile = ref.read(activeEquipmentProfileProvider);
      final profileId = activeProfile?.id;
      final brightnessTracker = ref.read(skyBrightnessTrackerProvider);

      if (cameraState.connectionState != DeviceConnectionState.connected ||
          cameraState.deviceId == null) {
        setErrorMessage('Camera not connected');
        return;
      }
      final cameraId = cameraState.deviceId!;

      // Without a chosen folder, flats go to `Flats` in the capture folder.
      // On a host that folder may not exist yet, so the capture folder is
      // what gets checked; the host creates the rest when it writes.
      final chosen = runSettings.savePath;
      final usesCaptureFolder = chosen == null || chosen.isEmpty;
      var savePath = usesCaptureFolder
          ? (ref.read(appSettingsProvider).valueOrNull?.imageOutputPath ?? '')
                .trim()
          : chosen;
      if (savePath.isEmpty) {
        setErrorMessage(
          'No folder for flats: choose one, or set the capture folder in '
          'Settings.',
        );
        return;
      }
      if (hostFiles != null) {
        try {
          savePath = await validateRemoteFlatOutputDirectory(
            hostFiles,
            savePath,
          );
        } catch (error) {
          setErrorMessage(
            'Flat-frame save path is not usable on the imaging host: ${userFacingError(error)}',
          );
          setStatusMessage('Failed: choose a writable host folder.');
          return;
        }
      }
      if (usesCaptureFolder) {
        savePath = defaultFlatFolder(savePath, onHost: hostFiles != null)!;
      }

      final queue = _buildFilterQueue();
      if (queue.isEmpty) {
        setErrorMessage('No filters selected');
        return;
      }
      final wheel = ref.read(filterWheelStateProvider);
      if (queue.length > 1 &&
          wheel.connectionState != DeviceConnectionState.connected) {
        setErrorMessage(
          'Connect a filter wheel to capture flats for several filters. '
          'Without a wheel, capture one manually installed filter at a time.',
        );
        return;
      }

      // The mode tabs stay tappable during a run for browsing; the run keeps
      // the mode it started in.
      final runMode = state.mode;
      final runTwilightMode = state.twilightMode;

      // Quick and batch flats are lit by the light source; sky flats by the
      // sky, and they never touch the panel.
      final FlatPanel? panel;
      if (runMode != FlatWizardMode.skyFlats &&
          lightSource == FlatLightSource.panel) {
        panel = ref.read(flatPanelProvider);
        if (panel == null) {
          setErrorMessage(
            'No flat panel is connected. Connect it in Equipment, or choose '
            '"Light already on".',
          );
          return;
        }
      } else {
        panel = null;
      }
      leaveCoverClosed = runSettings.leaveCoverClosed;

      // Every filter override is checked before the first exposure.
      final baseConfig = await ref
          .read(flatCameraConfigProvider.notifier)
          .resolve(
            fallbackBinX: runSettings.binning,
            fallbackBinY: runSettings.binning,
            failIfStale: true,
          );
      if (!baseConfig.rangeKnown) {
        setErrorMessage(
          'Could not determine the connected camera\'s ADU range. '
          'Reconnect the camera or refresh its capabilities before starting '
          'automatic flat calibration.',
        );
        setStatusMessage('Failed: the camera ADU range is unknown.');
        return;
      }
      final liveCameraAfterResolve = ref.read(cameraStateProvider);
      if (liveCameraAfterResolve.connectionState !=
              DeviceConnectionState.connected ||
          liveCameraAfterResolve.deviceId != cameraId ||
          liveCameraAfterResolve.isExposing) {
        setErrorMessage(
          'Camera changed state while preparing flat capture. Try again once '
          'the camera is connected and idle.',
        );
        setStatusMessage('Failed: the camera changed while preparing.');
        return;
      }

      for (final queued in queue) {
        final count =
            queued.settings.frameCountOverride ?? runSettings.frameCount;
        if (count < 1 || count > 999) {
          throw StateError(
            '${queued.settings.label}: frame count must be 1–999.',
          );
        }
      }
      final filterConfigs = {
        for (final queued in queue)
          queued.originalIndex: baseConfig.forFilter(queued.settings),
      };

      _prepareFiltersForRun(queue);
      ref.read(flatRunOutputProvider.notifier).state = FlatRunOutput(
        remote: hostFiles != null,
      );
      state = state.copyWith(
        isCapturing: true,
        errorMessage: null,
        warningMessage: null,
        statusMessage: 'Initializing...',
        aduHistory: const [],
        currentFrameIndex: 0,
        panel: panel == null ? null : FlatPanelView(name: panel.name),
      );

      // On a linked client the folder is the host's, joined in its style.
      final paths = hostFiles != null ? hostPathContext(savePath) : p.context;
      var baseSavePath = savePath;
      if (runSettings.createDateSubfolder) {
        baseSavePath = paths.join(
          baseSavePath,
          ClockFormat.date(DateTime.now()),
        );
      }
      final createOutputLocally = hostFiles == null;
      await prepareFlatOutputDirectory(
        baseSavePath,
        createLocally: createOutputLocally,
      );

      var cancelled = false;
      String? haltError;

      if (panel != null) {
        final session = FlatPanelSession(
          panel,
          onChanged: (view) {
            if (mounted) state = state.copyWith(panel: view);
          },
        );
        panelSession = session;
        setStatusMessage('Preparing ${panel.name}...');
        try {
          await session.prepare(cancelled: () => cancelToken.isCancelled);
        } on FlatPanelException catch (e) {
          haltError = '${e.message} Run stopped.';
        }
      }

      for (final queued in queue) {
        if (haltError != null) break;
        if (cancelToken.isCancelled) {
          cancelled = true;
          break;
        }

        final liveCamera = ref.read(cameraStateProvider);
        if (liveCamera.connectionState != DeviceConnectionState.connected ||
            liveCamera.deviceId == null) {
          haltError = 'Camera disconnected: run stopped.';
          break;
        }

        final idx = queued.originalIndex;
        final filterSetting = queued.settings;
        final tuning = state.globalSettings;
        final config = filterConfigs[idx]!;
        final historyGain = config.gain ?? cameraState.gain ?? 0;
        setCurrentFilterIndex(idx);
        updateFilterStatus(idx, FilterCalibrationStatus.calibrating);
        setStatusMessage('Calibrating ${filterSetting.label}...');

        // The unfiltered row names no slot, so there is nothing to move to.
        final moveError = filterSetting.hasFilter
            ? await moveFilterWheelAndWait(
                filterSetting.filterPosition,
                cancelToken,
              )
            : null;
        if (cancelToken.isCancelled) {
          updateFilterStatus(idx, FilterCalibrationStatus.skipped);
          cancelled = true;
          break;
        }
        if (moveError != null) {
          // A flat through an unknown filter is worse than no flat.
          updateFilterStatus(idx, FilterCalibrationStatus.failed);
          haltError = '${filterSetting.label}: $moveError: run stopped.';
          break;
        }

        final histogramTarget =
            filterSetting.histogramTargetOverride ?? tuning.histogramTarget;
        final targetAdu = FlatExposureCalculator.histogramPercentToAdu(
          histogramTarget,
          maxAdu: config.maxAdu,
        ).toDouble();
        final tolerance =
            filterSetting.toleranceOverride ?? tuning.tolerancePercent;
        final minExp = filterSetting.minExposureOverride ?? tuning.minExposure;
        final maxExp = filterSetting.maxExposureOverride ?? tuning.maxExposure;

        final calibration = await flatService.searchExposure(
          deviceId: cameraId,
          filter: filterSetting.label,
          config: config,
          targetAdu: targetAdu,
          tolerance: tolerance,
          minExposure: minExp,
          maxExposure: maxExp,
          light: switch (panelSession) {
            final session? => DrivenPanelLight(
              exposure: runSettings.panelExposure,
              maxBrightness: session.maxBrightness,
              startBrightness: _learnedBrightness(
                filterSetting,
                runSettings.panelExposure,
              ),
              setBrightness: session.setBrightness,
            ),
            null when runMode == FlatWizardMode.skyFlats => TwilightFlatLight(
              tracker: brightnessTracker,
              historicalExposure: filterSetting.suggestedExposure,
            ),
            null => const SteadyFlatLight(),
          },
          cancelToken: cancelToken,
          onProgress: (progress) {
            final exposure = progress.exposure;
            final adu = progress.adu;
            addAduMeasurement(exposure, adu);
            updateFilterCalibration(idx, exposure, adu);
            final brightness = progress.brightness;
            if (brightness != null) {
              updateFilterPanelResult(idx, brightness: brightness);
            }
            setStatusMessage(_searchStatus(filterSetting.label, progress));
          },
        );
        if (panelSession != null) {
          updateFilterPanelResult(
            idx,
            brightness: calibration.panelBrightness,
            note: calibration.success
                ? calibration.note
                : calibration.errorMessage,
          );
        }

        if (calibration.cancelled) {
          updateFilterStatus(idx, FilterCalibrationStatus.skipped);
          cancelled = true;
          break;
        }
        if (calibration.haltRun) {
          // A camera that timed out or may still be exposing must not start
          // another exposure.
          updateFilterStatus(idx, FilterCalibrationStatus.failed);
          haltError = calibration.cameraStateUnknown
              ? '${filterSetting.label}: '
                    '${calibration.errorMessage ?? "camera state unknown"}: '
                    'run stopped; check the camera.'
              : '${filterSetting.label}: '
                    '${calibration.errorMessage ?? "exposure timed out"}: '
                    'run stopped.';
          break;
        }
        if (!calibration.success) {
          updateFilterStatus(idx, FilterCalibrationStatus.failed);
          setWarningMessage(
            '${filterSetting.label}: '
            '${calibration.errorMessage ?? "Calibration failed"}',
          );
          continue; // move on to the next filter
        }

        updateFilterCalibration(idx, calibration.exposure, calibration.adu);
        updateFilterStatus(idx, FilterCalibrationStatus.capturing);

        var filterSavePath = baseSavePath;
        if (runSettings.createFilterSubfolders && filterSetting.hasFilter) {
          filterSavePath = paths.join(
            baseSavePath,
            _sanitizeComponent(filterSetting.filterName),
          );
          await prepareFlatOutputDirectory(
            filterSavePath,
            createLocally: createOutputLocally,
          );
        }

        final frameCount =
            (filterSetting.frameCountOverride ?? tuning.frameCount).clamp(
              1,
              999,
            );
        var savedCount = 0;
        var frameCancelled = false;
        var frameHalted = false;

        // Every frame's ADU steers the next exposure, so the frames stay in
        // the tolerance band while twilight changes the sky; see
        // [FlatExposureFollower]. A frame that lands outside the band is not
        // saved and not counted (as in NINA): a flat at the wrong level
        // calibrates worse than one fewer flat.
        final follower = FlatExposureFollower(
          targetAdu: targetAdu,
          tolerancePercent: tolerance,
          minExposure: minExp,
          maxExposure: maxExp,
          changingLight: runMode == FlatWizardMode.skyFlats,
        );
        follower.record(
          exposure: calibration.exposure,
          adu: calibration.adu,
          start: DateTime.now().subtract(
            Duration(microseconds: (calibration.exposure * 1e6).round()),
          ),
        );
        var frameExposure = calibration.exposure;
        var discarded = 0;
        var discardedInARow = 0;
        String? lightStop;

        for (int frameNum = 1; frameNum <= frameCount; frameNum++) {
          if (cancelToken.isCancelled) {
            frameCancelled = true;
            break;
          }

          switch (follower.next(plannedStart: DateTime.now())) {
            case FlatExposureNext(exposure: final planned):
              frameExposure = planned;
            case FlatExposureOutOfRange(:final tooDark, :final neededExposure):
              lightStop = tooDark
                  ? '${filterSetting.label}: the sky is now too dark '
                        'for flats. The target needs '
                        '${QuantityFormat.exposure(neededExposure)}, over the '
                        '${QuantityFormat.exposure(maxExp)} maximum exposure. '
                        'Stopped with $savedCount of $frameCount frames.'
                  : '${filterSetting.label}: the sky is now too bright '
                        'for flats. The target needs '
                        '${QuantityFormat.exposure(neededExposure)}, under the '
                        '${QuantityFormat.exposure(minExp)} minimum exposure. '
                        'Stopped with $savedCount of $frameCount frames.';
          }
          if (lightStop != null) break;

          final frameCamera = ref.read(cameraStateProvider);
          if (frameCamera.connectionState != DeviceConnectionState.connected ||
              frameCamera.deviceId == null) {
            frameHalted = true;
            haltError = 'Camera disconnected: run stopped.';
            break;
          }

          setCurrentFrameIndex(frameNum);
          setStatusMessage(
            '${filterSetting.label}: Capturing frame $frameNum/$frameCount',
          );
          final frameStart = DateTime.now();
          setExposing(true, startTime: frameStart, duration: frameExposure);

          final capture = await flatService.exposeAndAwait(
            deviceId: cameraId,
            exposureTime: frameExposure,
            gain: config.gain,
            offset: config.offset,
            binX: config.binX,
            binY: config.binY,
            cancelToken: cancelToken,
          );
          setExposing(false);

          if (capture.isCancelled) {
            frameCancelled = true;
            break;
          }

          if (capture.isTimedOut) {
            frameHalted = true;
            haltError = capture.cameraQuiescent
                ? '${filterSetting.label} frame $frameNum timed out. '
                      'Run stopped.'
                : '${filterSetting.label} frame $frameNum timed out and '
                      'the camera could not be confirmed idle. Run stopped; '
                      'check the camera.';
            break;
          }

          if (capture.outcome != FlatFrameOutcome.completed) {
            setWarningMessage(
              '${filterSetting.label} frame $frameNum failed: '
              '${capture.error ?? "capture failed"}',
            );
            continue;
          }

          final frameAdu = capture.image?.stats.mean;
          if (frameAdu != null) {
            follower.record(
              exposure: frameExposure,
              adu: frameAdu,
              start: frameStart,
            );
            addAduMeasurement(frameExposure, frameAdu);
            if (!follower.inBand(frameAdu)) {
              discarded++;
              discardedInARow++;
              setWarningMessage(
                '${filterSetting.label}: $discarded frame'
                '${discarded == 1 ? '' : 's'} outside the '
                '±${tolerance.toStringAsFixed(0)}% band not kept (last '
                '${frameAdu.round()} ADU at '
                '${QuantityFormat.exposure(frameExposure)}); adjusting the '
                'exposure.',
              );
              if (discardedInARow >= calibrationAttempts) {
                lightStop =
                    '${filterSetting.label}: $discardedInARow frames in a '
                    'row landed outside the band. Stopped with $savedCount '
                    'of $frameCount frames. Raise "Exposure calibration '
                    'attempts" or widen the tolerance.';
                break;
              }
              frameNum--; // not counted toward the requested frames
              continue;
            }
            discardedInARow = 0;
          }

          final captureTime = DateTime.now();
          final String filePath;
          try {
            final requestedPath = await ref
                .read(imagingServiceProvider)
                .keeperFilePath(
                  folder: filterSavePath,
                  exposureSettings: ExposureSettings(
                    exposureTime: frameExposure,
                    gain: historyGain,
                    offset: config.offset ?? cameraState.offset ?? 0,
                    binningX: config.binX,
                    binningY: config.binY,
                    frameType: FrameType.flat,
                    filter: filterSetting.filterOrNull,
                  ),
                  targetName: FrameType.flat.imageType,
                );
            filePath = await backend.saveFitsFromLastCapture(
              deviceId: cameraId,
              filePath: requestedPath,
              keepCameraFile: true,
              headerData: await manualFrameHeader(
                ref,
                frameType: FrameType.flat.imageType,
                filter: filterSetting.filterOrNull,
                exposureTime: frameExposure,
                startedAtUtc: captureTime,
                gain: config.gain,
                offset: config.offset,
                binX: config.binX,
                binY: config.binY,
              ),
            );
          } catch (e) {
            setWarningMessage(
              '${filterSetting.label} frame $frameNum save failed: $e',
            );
            continue;
          }

          savedCount++;
          await _recordSavedFlat(
            backend: backend,
            filePath: filePath,
            filter: filterSetting,
            exposureSeconds: frameExposure,
            capturedAt: captureTime,
            gain: config.gain,
            offset: config.offset,
            binX: config.binX,
            binY: config.binY,
          );
          incrementFilterCapturedCount(idx);
          final image = capture.image;
          if (image != null) {
            setLastImage(filePath, image);
            updateFilterCalibration(idx, frameExposure, image.stats.mean);
          }
        }

        final FilterCalibrationStatus finalStatus;
        if (savedCount == 0) {
          finalStatus = frameCancelled
              ? FilterCalibrationStatus.skipped
              : FilterCalibrationStatus.failed;
        } else if (savedCount < frameCount) {
          finalStatus = FilterCalibrationStatus.partial;
        } else {
          finalStatus = FilterCalibrationStatus.complete;
        }
        updateFilterStatus(idx, finalStatus);

        if (savedCount > 0) {
          await _recordFlatHistory(
            backend: backend,
            db: db,
            profileId: profileId,
            filter: filterSetting,
            exposure: calibration.exposure,
            adu: calibration.adu,
            gain: historyGain,
            binning: config.binX,
            panelBrightness: calibration.panelBrightness,
            brightnessTracker: brightnessTracker,
            runMode: runMode,
            runTwilightMode: runTwilightMode,
            histogramTarget: histogramTarget,
          );
        }

        // The light ran out of range, or kept leaving the band: this filter
        // stops with what it has and the run moves on. A notice, not a halt;
        // set last so a later notice for this filter does not hide it.
        if (lightStop != null) setWarningMessage(lightStop);

        if (frameHalted) break;

        if (frameCancelled || cancelToken.isCancelled) {
          cancelled = true;
          break;
        }
      }

      if (haltError != null) {
        setStatusMessage(haltError);
        setErrorMessage(haltError);
      } else {
        _setFinalStatus(queue: queue, cancelled: cancelled);
      }
    } catch (e, st) {
      Log.error(
        'FlatWizard: capture run failed: $e',
        source: 'FlatWizardNotifier',
        error: e,
        stackTrace: st,
      );
      setErrorMessage('Capture failed: ${userFacingError(e)}');
      setStatusMessage('Capture failed.');
    } finally {
      // The light goes off and the cover goes back however the run ended.
      final session = panelSession;
      if (session != null) {
        try {
          final problems = await session.finish(
            leaveCoverClosed: leaveCoverClosed,
          );
          if (problems.isNotEmpty && mounted) {
            setWarningMessage('${session.panel.name}: ${problems.join(' ')}');
          }
        } on Object catch (e, st) {
          Log.error(
            'FlatWizard: panel teardown failed: $e',
            source: 'FlatWizardNotifier',
            error: e,
            stackTrace: st,
          );
        }
      }
      _running = false;
      state = state.copyWith(isCapturing: false, isExposing: false);
      if (!ref.read(flatRunOutputProvider).isEmpty) {
        try {
          unawaited(ref.read(calibrationBacklogProvider.notifier).refresh());
        } on Object catch (e) {
          Log.warning(
            'FlatWizard: calibration backlog refresh skipped: $e',
            source: 'FlatWizardNotifier',
          );
        }
      }
    }
  }

  /// Keep a saved flat for the run's "Build master flat" step and, when the
  /// frames are on this computer, record it so it waits in the calibration
  /// library like any other raw calibration frame until a master covers it.
  Future<void> _recordSavedFlat({
    required SkotiqBackend backend,
    required String filePath,
    required FlatFilterSettings filter,
    required double exposureSeconds,
    required DateTime capturedAt,
    required int? gain,
    required int? offset,
    required int binX,
    required int binY,
  }) async {
    final output = ref.read(flatRunOutputProvider);
    final existing =
        output.filters[filter.label] ??
        FlatRunFilterOutput(
          filter: filter.label,
          exposureSeconds: exposureSeconds,
          gain: gain,
          offset: offset,
          binX: binX,
          binY: binY,
          paths: const [],
        );
    ref.read(flatRunOutputProvider.notifier).state = FlatRunOutput(
      filters: {...output.filters, filter.label: existing.withPath(filePath)},
      remote: output.remote,
    );
    if (ref.read(isRemoteModeProvider)) return;
    try {
      await ref
          .read(calibrationBacklogServiceProvider)
          .recordCapturedFlat(
            filePath: filePath,
            exposureSeconds: exposureSeconds,
            capturedAt: capturedAt,
            filter: filter.filterOrNull,
            gain: gain,
            offset: offset,
            binX: binX,
            binY: binY,
            sensorTemp: ref.read(cameraStateProvider).temperature,
          );
    } catch (e, st) {
      Log.warning(
        'FlatWizard: could not record $filePath: $e',
        source: 'FlatWizardNotifier',
        error: e,
        stackTrace: st,
      );
      setWarningMessage(
        '${filter.label}: frames saved, but they were not added to the '
        'calibration library ($e).',
      );
    }
  }

  /// The status line for one test exposure, in the words of its light.
  String _searchStatus(String filter, FlatSearchProgress progress) {
    final exposure = QuantityFormat.exposure(progress.exposure, space: false);
    final adu = progress.adu.toStringAsFixed(0);
    if (progress.brightness case final brightness?) {
      return '$filter: brightness $brightness, $exposure, ADU $adu';
    }
    if (progress.status case final status?) {
      return '$filter: $status ($exposure, ADU: $adu)';
    }
    return '$filter: Iteration ${progress.iteration} ($exposure, ADU: $adu)';
  }

  /// Where a filter's brightness search starts: its last panel brightness,
  /// scaled to the exposure this run holds.
  int? _learnedBrightness(FlatFilterSettings filter, double panelExposure) {
    final brightness = filter.suggestedPanelBrightness;
    if (brightness == null) return null;
    final exposure = filter.suggestedPanelExposure;
    if (exposure == null || exposure <= 0 || panelExposure <= 0) {
      return brightness;
    }
    return (brightness * exposure / panelExposure).round();
  }

  /// Build the ordered list of filters to capture, each paired with its STABLE
  /// index into `filterSettings`.
  ///
  /// Quick mode captures ONLY the currently-selected filter, carrying its real
  /// row index (not 0) so its status/count updates hit the right row. Batch/sky
  /// modes capture every enabled filter, each carrying its true row index so a
  /// disabled leading filter does not shift the mapping.
  List<_QueuedFilter> _buildFilterQueue() {
    final filters = state.filterSettings;
    if (state.mode == FlatWizardMode.quick) {
      final idx = state.currentFilterIndex;
      if (filters.isNotEmpty && idx >= 0 && idx < filters.length) {
        return [_QueuedFilter(idx, filters[idx])];
      }
      return const [];
    }
    final queue = <_QueuedFilter>[];
    for (var i = 0; i < filters.length; i++) {
      if (filters[i].enabled) queue.add(_QueuedFilter(i, filters[i]));
    }
    return queue;
  }

  /// Reset the queued filters to a clean per-run state (pending, zero saved
  /// count, no exposure or level found yet) so the final summary and progress
  /// reflect THIS run, not a prior one. Filters not in the queue keep their
  /// state.
  void _prepareFiltersForRun(List<_QueuedFilter> queue) {
    final updated = [...state.filterSettings];
    for (final q in queue) {
      if (q.originalIndex < 0 || q.originalIndex >= updated.length) continue;
      updated[q.originalIndex] = updated[q.originalIndex].copyWith(
        status: FilterCalibrationStatus.pending,
        capturedCount: 0,
        calibratedExposure: null,
        currentAdu: null,
        panelBrightness: null,
        note: null,
      );
    }
    state = state.copyWith(filterSettings: updated);
  }

  /// Compute and persist a truthful final status from the LIVE filter rows
  /// (never an immutable snapshot captured at loop start).
  void _setFinalStatus({
    required List<_QueuedFilter> queue,
    required bool cancelled,
  }) {
    var complete = 0;
    var partial = 0;
    var failed = 0;
    var framesSaved = 0;
    for (final q in queue) {
      if (q.originalIndex < 0 ||
          q.originalIndex >= state.filterSettings.length) {
        continue;
      }
      final f = state.filterSettings[q.originalIndex];
      switch (f.status) {
        case FilterCalibrationStatus.complete:
          complete++;
          break;
        case FilterCalibrationStatus.partial:
          partial++;
          break;
        case FilterCalibrationStatus.failed:
          failed++;
          break;
        default:
          break;
      }
      framesSaved += f.capturedCount;
    }

    if (cancelled) {
      setStatusMessage(
        'Canceled: saved $framesSaved frame${framesSaved == 1 ? '' : 's'}; '
        '$complete complete, $partial partial.',
      );
      return;
    }
    if (complete == queue.length && partial == 0 && failed == 0) {
      setStatusMessage(
        'Complete: ${queue.length} filter${queue.length == 1 ? '' : 's'}, '
        '$framesSaved frame${framesSaved == 1 ? '' : 's'} saved.',
      );
      return;
    }
    if (complete == 0 && partial == 0) {
      setStatusMessage('Failed: no frames saved.');
      setErrorMessage('Flat capture failed: no frames were saved.');
      return;
    }
    setStatusMessage(
      'Finished with issues: $complete complete, $partial partial, '
      '$failed failed; $framesSaved frame${framesSaved == 1 ? '' : 's'} saved.',
    );
  }

  /// Move the filter wheel to [position] and wait for it to actually settle.
  ///
  /// Returns `null` on success (or when there is no wheel, or the DEVICE — not
  /// the cached provider — confirms it is already at [position]). Returns an
  /// actionable error string when the move itself FAILS (the
  /// driver threw) — the caller must then STOP the run rather than capture a
  /// flat through an unknown filter.
  ///
  /// Settle is STATE-DRIVEN, not a blind fixed delay: after a short floor (to
  /// bridge the gap before a just-started move is reflected in the polled wheel
  /// state), it waits until the wheel reports it is no longer moving AND has
  /// reached [position]. A backend that does not report a position is not
  /// considered settled: after [maxWait] the move fails closed so a flat is
  /// never captured through an unknown filter. A cooperative cancel
  /// short-circuits the wait promptly.
  Future<String?> moveFilterWheelAndWait(
    int position,
    FlatCancelToken cancelToken, {
    Duration maxWait = const Duration(seconds: 15),
    Duration pollInterval = const Duration(milliseconds: 100),
    Duration settleFloor = const Duration(milliseconds: 150),
  }) async {
    final fwState = ref.read(filterWheelStateProvider);
    if (fwState.connectionState != DeviceConnectionState.connected ||
        fwState.deviceId == null) {
      return null; // no wheel to drive
    }
    final deviceBackend = ref.read(deviceBackendProvider);
    final fwNotifier = ref.read(filterWheelStateProvider.notifier);

    // Confirm where the wheel REALLY is before deciding the move can be
    // skipped. `filterWheelSetPosition` publishes no position event, so a wheel
    // driven by anything that does not poll afterwards — the headless
    // /filterwheel/position endpoint the web dashboard uses, or a settle that
    // timed out — leaves this provider stale. Trusting the cached position here
    // would skip the move and shoot the flat through whichever filter is
    // actually in the path. An unreadable status is not treated as "already
    // there": fall through and command the move.
    var settledHere = false;
    try {
      final status = await deviceBackend.getFilterWheelStatus(
        fwState.deviceId!,
      );
      // A negative position is the drivers' "in transit" encoding, same as
      // DeviceService treats it.
      final isMoving = status.moving || status.position < 0;
      fwNotifier.updatePosition(status.position);
      fwNotifier.setMoving(isMoving);
      settledHere = !isMoving && status.position == position;
    } catch (e) {
      Log.warning(
        'FlatWizard: could not confirm the wheel position before moving to '
        '$position ($e) — commanding the move rather than assuming',
        source: 'FlatWizardNotifier',
      );
    }
    if (settledHere) {
      return null; // confirmed already at the target
    }

    try {
      await deviceBackend.filterWheelSetPosition(fwState.deviceId!, position);
    } catch (e) {
      Log.error(
        'FlatWizard: filter wheel move to $position failed: $e',
        source: 'FlatWizardNotifier',
        error: e,
      );
      return 'filter wheel failed to move ($e)';
    }

    // Floor: give the driver/state a moment to register that the move started
    // so an async wheel that reports `isMoving` a beat late is not mistaken for
    // already-settled (which would expose mid-move). Skipped on cancel.
    if (!cancelToken.isCancelled) {
      await Future<void>.delayed(settleFloor);
    }

    // Nothing else polls the wheel during a flat run, so each pass reads the
    // device and refreshes the provider.
    var waited = Duration.zero;
    while (waited < maxWait) {
      if (cancelToken.isCancelled) return null; // caller handles the cancel

      final live = ref.read(filterWheelStateProvider);
      if (live.connectionState != DeviceConnectionState.connected ||
          live.deviceId != fwState.deviceId) {
        return 'filter wheel disconnected before reaching position $position';
      }

      try {
        final status = await deviceBackend.getFilterWheelStatus(
          fwState.deviceId!,
        );
        // A negative position is the drivers' "in transit" encoding, same as
        // DeviceService treats it.
        final isMoving = status.moving || status.position < 0;
        fwNotifier.updatePosition(status.position);
        fwNotifier.setMoving(isMoving);
        if (!isMoving && status.position == position) return null; // settled
      } catch (e) {
        return 'filter wheel status read failed while settling ($e)';
      }

      await Future<void>.delayed(pollInterval);
      waited += pollInterval;
    }
    // A named-filter exposure is unsafe while position is unverified. Stop
    // rather than silently photographing through whichever filter happens to
    // be in the optical path.
    Log.warning(
      'FlatWizard: filter wheel settle not confirmed within '
      '${maxWait.inSeconds}s (stopping fail-safe)',
      source: 'FlatWizardNotifier',
    );
    return 'filter wheel did not confirm position $position within '
        '${maxWait.inSeconds}s';
  }

  /// Record a completed filter's calibration to flat history. Preserves the
  /// remote-vs-local routing exactly: on a linked client the record is
  /// posted to the master (so its library learns from the remote session);
  /// otherwise it is written to the local DAO. Never throws — a history-write
  /// failure must not fail the capture (the frames are already on disk).
  Future<void> _recordFlatHistory({
    required SkotiqBackend backend,
    required dynamic db,
    required int? profileId,
    required FlatFilterSettings filter,
    required double exposure,
    required double adu,
    required int gain,
    required int binning,
    required int? panelBrightness,
    required SkyBrightnessTracker brightnessTracker,
    required FlatWizardMode runMode,
    required TwilightMode runTwilightMode,
    required double histogramTarget,
  }) async {
    try {
      final skyAduRate = runMode == FlatWizardMode.skyFlats
          ? brightnessTracker.calculateRate()
          : null;
      final twilightPhase = runMode == FlatWizardMode.skyFlats
          ? (runTwilightMode == TwilightMode.dawn ? 'dawn' : 'dusk')
          : null;
      final remote = ref.read(linkedHostCalibrationFramesProvider);
      if (remote != null) {
        await remote.recordFlat(
          filter: filter.filterName,
          exposureDuration: exposure,
          adu: adu.toInt(),
          histogramTarget: histogramTarget,
          gain: gain,
          binning: binning,
          panelBrightness: panelBrightness,
          skyAduRate: skyAduRate,
          twilightPhase: twilightPhase,
          equipmentProfileId: profileId,
        );
      } else {
        await db.flatHistoryDao.recordCalibration(
          filterName: filter.filterName,
          exposureTime: exposure,
          histogramTarget: histogramTarget,
          actualAdu: adu.toInt(),
          gain: gain,
          binning: binning,
          panelBrightness: panelBrightness,
          equipmentProfileId: profileId,
          skyAduRate: skyAduRate,
          twilightPhase: twilightPhase,
        );
      }
    } catch (e, st) {
      Log.warning(
        'FlatWizard: failed to record calibration to flat history for '
        '${filter.label}: $e',
        source: 'FlatWizardNotifier',
        error: e,
        stackTrace: st,
      );
      setWarningMessage(
        '${filter.label}: frames saved, but the flat library did not record this '
        'calibration ($e).',
      );
    }
  }
}
