// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

part of '../flat_wizard_provider.dart';

/// Settings, filter-list and one-line state operations for
/// [FlatWizardNotifier].
extension FlatWizardSettingsOps on FlatWizardNotifier {
  void setMode(FlatWizardMode mode) {
    state = state.copyWith(mode: mode);
  }

  void setTwilightMode(TwilightMode mode) {
    state = state.copyWith(twilightMode: mode);
  }

  void updateGlobalSettings(FlatWizardGlobalSettings settings) {
    _settingsRevision++;
    state = state.copyWith(globalSettings: settings);
    _persistGlobalSettings();
  }

  void setHistogramTarget(double percent) {
    _settingsRevision++;
    state = state.copyWith(
      globalSettings: state.globalSettings.copyWith(
        histogramTarget: percent.clamp(0, 100),
      ),
    );
    _persistGlobalSettings();
  }

  void setTolerance(double percent) {
    _settingsRevision++;
    state = state.copyWith(
      globalSettings: state.globalSettings.copyWith(
        tolerancePercent: percent.clamp(1, 25),
      ),
    );
    _persistGlobalSettings();
  }

  void setFrameCount(int count) {
    _settingsRevision++;
    state = state.copyWith(
      globalSettings: state.globalSettings.copyWith(
        frameCount: count.clamp(1, 999),
      ),
    );
    _persistGlobalSettings();
  }

  /// Choose what lights quick and batch flats.
  void setLightSource(FlatLightSource source) {
    _settingsRevision++;
    state = state.copyWith(
      globalSettings: state.globalSettings.copyWith(lightSource: source),
    );
    _persistGlobalSettings();
  }

  /// The exposure panel flats hold while brightness is tuned, kept inside the
  /// exposure range.
  void setPanelExposure(double seconds) {
    _settingsRevision++;
    final s = state.globalSettings;
    state = state.copyWith(
      globalSettings: s.copyWith(
        panelExposure: seconds.clamp(s.minExposure, s.maxExposure).toDouble(),
      ),
    );
    _persistGlobalSettings();
  }

  void setLeaveCoverClosed(bool leaveClosed) {
    _settingsRevision++;
    state = state.copyWith(
      globalSettings: state.globalSettings.copyWith(
        leaveCoverClosed: leaveClosed,
      ),
    );
    _persistGlobalSettings();
  }

  void setSavePath(String? path) {
    _settingsRevision++;
    state = state.copyWith(
      globalSettings: state.globalSettings.copyWith(savePath: path),
    );
    _persistGlobalSettings();
  }

  /// Restore the persisted user-facing global-settings fields so the
  /// operator does not re-pick the flat folder (and re-tune targets) every
  /// launch. Applies the stored values onto the current defaults and no-ops on
  /// a missing/malformed record (falling back to defaults, logged like the
  /// file's other fault paths) or once a run or a user edit already owns the
  /// settings (the revision + [_running] guards). A store failure must never
  /// surface to the UI, so it is swallowed after logging.
  Future<void> _hydrateGlobalSettings({bool restoreSavePath = true}) async {
    final revisionAtStart = _settingsRevision;
    try {
      final raw = await ref
          .read(settingsDaoProvider)
          .read(StoreSettings.flatWizard);
      if (raw == null) return;
      // A run in flight or an eager user edit owns the live settings — never
      // clobber it with the stale on-disk value.
      if (_captureActive || _settingsRevision != revisionAtStart) {
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final current = state.globalSettings;
      state = state.copyWith(
        globalSettings: current.copyWith(
          savePath: restoreSavePath
              ? decoded['savePath'] as String?
              : current.savePath,
          histogramTarget:
              (decoded['histogramTarget'] as num?)?.toDouble() ??
              current.histogramTarget,
          tolerancePercent:
              (decoded['tolerancePercent'] as num?)?.toDouble() ??
              current.tolerancePercent,
          frameCount:
              (decoded['frameCount'] as num?)?.toInt() ?? current.frameCount,
          createDateSubfolder:
              decoded['createDateSubfolder'] as bool? ??
              current.createDateSubfolder,
          createFilterSubfolders:
              decoded['createFilterSubfolders'] as bool? ??
              current.createFilterSubfolders,
          lightSource:
              FlatLightSource.values.asNameMap()[decoded['lightSource']] ??
              current.lightSource,
          panelExposure:
              (decoded['panelExposure'] as num?)?.toDouble() ??
              current.panelExposure,
          leaveCoverClosed:
              decoded['leaveCoverClosed'] as bool? ?? current.leaveCoverClosed,
        ),
      );
    } catch (e) {
      Log.warning(
        'FlatWizard: could not restore persisted global settings (using '
        'defaults): $e',
        source: 'FlatWizardNotifier',
        error: e,
      );
    }
  }

  /// Persist the user-facing global-settings fields so they survive an app
  /// restart. Fire-and-forget: a settings-store failure must NEVER block or
  /// fail the UI, so it is surfaced only to the app log, mirroring
  /// [_recordFlatHistory]'s
  /// non-fatal fault handling. `savePath` is the ACTIVE backend's path;
  /// [runCapture] re-validates a remote path at start, so a stale last-used
  /// value fails closed rather than writing to the wrong host.
  void _persistGlobalSettings() {
    final s = state.globalSettings;
    final payload = jsonEncode(<String, Object?>{
      'savePath': s.savePath,
      'histogramTarget': s.histogramTarget,
      'tolerancePercent': s.tolerancePercent,
      'frameCount': s.frameCount,
      'createDateSubfolder': s.createDateSubfolder,
      'createFilterSubfolders': s.createFilterSubfolders,
      'lightSource': s.lightSource?.name,
      'panelExposure': s.panelExposure,
      'leaveCoverClosed': s.leaveCoverClosed,
    });
    unawaited(
      ref
          .read(settingsDaoProvider)
          .write(StoreSettings.flatWizard, payload)
          .catchError((Object e) {
            Log.warning(
              'FlatWizard: failed to persist global settings: $e',
              source: 'FlatWizardNotifier',
              error: e,
            );
          }),
    );
  }

  /// Load one row per filter of [effectiveFiltersProvider], each with its
  /// saved settings and its suggested exposure.
  ///
  /// The wheel, profile and camera listeners often fire together; a load
  /// already running absorbs those calls into one follow-up load, so a
  /// companion asks the host for each filter's flat history once, not once per
  /// listener.
  Future<void> loadFilters() {
    final running = _filterLoad;
    if (running != null) {
      _filterReloadRequested = true;
      return running;
    }
    final load = () async {
      do {
        _filterReloadRequested = false;
        await _loadFiltersOnce();
      } while (_filterReloadRequested && mounted);
    }();
    _filterLoad = load;
    return load.whenComplete(() => _filterLoad = null);
  }

  Future<void> _loadFiltersOnce() async {
    // No-op while a capture run holds the busy latch. This rebuilds
    // `filterSettings` from scratch (statuses reset to pending, capturedCount to
    // 0), and the screen re-invokes it on every init (postFrameCallback); doing
    // so mid-run would wipe the live per-filter bookkeeping the truthful final
    // summary is computed from.
    if (_captureActive) return;

    final fwState = ref.read(filterWheelStateProvider);
    // A camera with no wheel and no profile filters gets one unfiltered row,
    // so it can take flats like any other.
    final effectiveFilters = ref.read(effectiveFiltersProvider);
    final filterNames = effectiveFilters.isEmpty
        ? const [flatNoFilterName]
        : effectiveFilters;

    final remote = ref.read(linkedHostCalibrationFramesProvider);
    final db = ref.read(databaseProvider);
    final profileId = ref.read(activeEquipmentProfileProvider)?.id;
    final row = _filterPreferences();
    final key = row.key;
    final revision = ++_filterRevision;
    if (_loadedFilterKey != null && _loadedFilterKey != key) {
      state = state.copyWith(filterSettings: const [], currentFilterIndex: 0);
    }
    final saved = <String, FlatFilterSettings>{};
    if (_loadedFilterKey == key) {
      for (final filter in state.filterSettings) {
        saved['${filter.filterPosition}:${filter.filterName}'] = filter;
      }
    } else {
      try {
        final raw = await ref.read(settingsDaoProvider).read(row);
        if (!mounted) return;
        if (raw != null) {
          for (final entry in jsonDecode(raw) as List) {
            final filter = FlatFilterSettings.fromJson(
              Map<String, dynamic>.from(entry as Map),
            );
            saved['${filter.filterPosition}:${filter.filterName}'] = filter;
          }
        }
      } catch (error) {
        Log.warning(
          'Could not restore flat filter settings: $error',
          source: 'FlatWizardNotifier',
        );
      }
      if (!mounted) return;
    }

    final filterSettings = <FlatFilterSettings>[];
    for (int i = 0; i < filterNames.length; i++) {
      final filterName = filterNames[i];

      // Suggestions come from flat history. On a remote client the local
      // `flat_history` table is empty (the master owns it), so they come from
      // the host's history via `listFlats` instead.
      final _FlatSuggestion suggested;
      if (remote != null) {
        suggested = await _remoteSuggestion(
          remote,
          filterName: filterName,
          profileId: profileId,
        );
      } else {
        final exposure = await db.flatHistoryDao.getSuggestedExposure(
          filterName: filterName,
          equipmentProfileId: profileId,
        );
        final panel = await db.flatHistoryDao.findMostRecentMatch(
          filterName: filterName,
          equipmentProfileId: profileId,
          panelOnly: true,
        );
        suggested = (
          exposure: exposure,
          panelBrightness: panel?.panelBrightness,
          panelExposure: panel?.exposureTime,
        );
      }
      if (!mounted) return;

      filterSettings.add(
        (saved['$i:$filterName'] ??
                FlatFilterSettings(filterName: filterName, filterPosition: i))
            .copyWith(
              suggestedExposure: suggested.exposure,
              suggestedPanelBrightness: suggested.panelBrightness,
              suggestedPanelExposure: suggested.panelExposure,
            ),
      );
    }

    if (_captureActive ||
        revision != _filterRevision ||
        key != _filterPreferences().key) {
      return;
    }
    _loadedFilterKey = key;

    // Point the quick-capture selection at the wheel's PHYSICAL position so a
    // fresh screen shoots the loaded filter, not row 0. `currentFilterIndex` is
    // otherwise only ever written by the run loop; nothing else syncs it to the
    // wheel. Fall back to 0 when the position is unknown or has no matching row.
    // Guaranteed not-running here (guard at the top), so this cannot disturb an
    // active run's progress index.
    var initialFilterIndex = 0;
    final currentPosition = fwState.currentPosition;
    if (currentPosition != null) {
      final match = filterSettings.indexWhere(
        (f) => f.filterPosition == currentPosition,
      );
      if (match >= 0) initialFilterIndex = match;
    }

    state = state.copyWith(
      filterSettings: filterSettings,
      currentFilterIndex: initialFilterIndex,
    );
  }

  /// The host's flat-history suggestions for [filterName], read the way the
  /// local DAO reads them: the average of the last few exposures taken
  /// without the driven panel, and the last panel brightness and exposure.
  Future<_FlatSuggestion> _remoteSuggestion(
    HostCalibrationFrames remote, {
    required String filterName,
    int? profileId,
  }) async {
    try {
      final entries = await remote.listFlats(
        filter: filterName,
        equipmentProfileId: profileId,
        limit: 20,
      );
      final unpaneled = entries
          .where((e) => e.panelBrightness == null)
          .take(FlatHistoryDao.suggestionSampleSize)
          .toList();
      final panel = entries.where((e) => e.panelBrightness != null).firstOrNull;
      return (
        exposure: unpaneled.isEmpty
            ? null
            : unpaneled.fold<double>(0, (s, e) => s + e.exposureDuration) /
                  unpaneled.length,
        panelBrightness: panel?.panelBrightness,
        panelExposure: panel?.exposureDuration,
      );
    } catch (e) {
      // A transport/host fault must not block the wizard from loading; the
      // user can still enter exposures manually (same outcome as a null DAO
      // read on the local path). But unlike an empty history, a fault is a
      // diagnosable condition — record it instead of silently conflating the
      // two so a misconfigured/offline host is visible in the logs.
      Log.warning(
        'FlatWizard: remote flat-history fetch failed for $filterName: $e',
        source: 'FlatWizardNotifier',
        error: e,
      );
      debugRemoteFaultSink?.call(e);
      return (exposure: null, panelBrightness: null, panelExposure: null);
    }
  }

  /// Toggle filter enabled state.
  ///
  /// No-op while a capture run holds the busy latch: the run captured its
  /// filter list (with stable original indices) at start, so enabling/disabling
  /// a filter mid-run would desynchronize those indices from the live list.
  void toggleFilter(int index, bool enabled) {
    if (_captureActive) return;
    if (index < 0 || index >= state.filterSettings.length) return;

    final updated = [...state.filterSettings];
    updated[index] = updated[index].copyWith(enabled: enabled);
    state = state.copyWith(filterSettings: updated);
    _persistFilterSettings();
  }

  /// Update per-filter settings. No-op while capturing (see [toggleFilter]).
  void updateFilterSettings(int index, FlatFilterSettings settings) {
    if (_captureActive) return;
    if (index < 0 || index >= state.filterSettings.length) return;

    final updated = [...state.filterSettings];
    updated[index] = settings;
    state = state.copyWith(filterSettings: updated);
    _persistFilterSettings();
  }

  /// The row holding the filter choices for the profile, camera and filter
  /// wheel in use.
  Setting<String?> _filterPreferences() => StoreSettings.flatWizardFilters.row(
    jsonEncode([
      ref.read(activeEquipmentProfileProvider)?.id,
      ref.read(cameraStateProvider).deviceId,
      ref.read(filterWheelStateProvider).deviceId,
    ]),
  );

  void _persistFilterSettings() {
    _filterRevision++;
    final row = _filterPreferences();
    _loadedFilterKey = row.key;
    // Only user choices survive a restart, never a previous run's progress.
    final payload = jsonEncode([
      for (final f in state.filterSettings)
        {
          'filterName': f.filterName,
          'filterPosition': f.filterPosition,
          'enabled': f.enabled,
          'gainOverride': f.gainOverride,
          'offsetOverride': f.offsetOverride,
          'frameCountOverride': f.frameCountOverride,
          'histogramTargetOverride': f.histogramTargetOverride,
          'toleranceOverride': f.toleranceOverride,
          'minExposureOverride': f.minExposureOverride,
          'maxExposureOverride': f.maxExposureOverride,
        },
    ]);
    final dao = ref.read(settingsDaoProvider);
    _filterSettingsWrite = _filterSettingsWrite
        .then((_) => dao.write(row, payload))
        .catchError((Object error) {
          Log.warning(
            'Could not save flat filter settings: $error',
            source: 'FlatWizardNotifier',
          );
        });
  }

  /// Auto-order filters for twilight. No-op while capturing (reorder guard).
  void autoOrderForTwilight() {
    if (_captureActive) return;
    if (state.filterSettings.isEmpty) return;

    // Define filter restrictiveness (higher = more restrictive = less light)
    const restrictiveness = {
      'Ha': 100,
      'H-alpha': 100,
      'Halpha': 100,
      'SII': 95,
      'S-II': 95,
      'S2': 95,
      'OIII': 90,
      'O-III': 90,
      'O3': 90,
      'NII': 85,
      'N-II': 85,
      'R': 50,
      'Red': 50,
      'G': 45,
      'Green': 45,
      'B': 40,
      'Blue': 40,
      'L': 10,
      'Lum': 10,
      'Luminance': 10,
      'Clear': 10,
    };

    int getRestrictiveness(String filter) {
      for (final entry in restrictiveness.entries) {
        if (filter.toLowerCase().contains(entry.key.toLowerCase())) {
          return entry.value;
        }
      }
      return 50; // Default middle value
    }

    final sorted = [...state.filterSettings];
    sorted.sort((a, b) {
      final aVal = getRestrictiveness(a.filterName);
      final bVal = getRestrictiveness(b.filterName);

      if (state.twilightMode == TwilightMode.dusk) {
        // Dusk (darkening): most restrictive first
        return bVal.compareTo(aVal);
      } else {
        // Dawn (brightening): least restrictive first
        return aVal.compareTo(bVal);
      }
    });

    state = state.copyWith(filterSettings: sorted);
  }

  void toggleAduGraph(bool show) {
    state = state.copyWith(showAduGraph: show);
  }

  void toggleFilterCards(bool show) {
    state = state.copyWith(showFilterCards: show);
  }

  void toggleHistogramOverlay(bool show) {
    state = state.copyWith(showHistogramOverlay: show);
  }

  /// Reserve startup before the UI awaits a save-location dialog. The capture
  /// run's own latch cannot engage until that dialog returns, so this prevents
  /// a second tab/button from opening another dialog in the meantime.
  bool reserveStartPrompt() {
    if (isBusy) return false;
    _startPromptReserved = true;
    return true;
  }

  void releaseStartPrompt() {
    _startPromptReserved = false;
  }

  void requestCancel() {
    final host = ref.read(linkedHostFlatWizardProvider);
    if (host != null) {
      if ((!_remoteBusy && _pendingHostStart == null) || cancelRequested) {
        return;
      }
      (_cancelToken ??= FlatCancelToken()).cancel();
      state = state.copyWith(statusMessage: 'Canceling...');
      // A cancel must reach the host after it has admitted our start.
      if (_pendingHostStart == null) unawaited(_cancelLinkedRun(host));
      return;
    }
    // Cooperative: flip the active run's token. The run's calibration and
    // frame loops poll it and race [FlatCancelToken.whenCancelled], so an
    // in-flight exposure is aborted rather than waited out.
    _cancelToken?.cancel();
    if (_running) {
      state = state.copyWith(statusMessage: 'Canceling...');
    }
  }

  bool get cancelRequested => _cancelToken?.isCancelled ?? false;

  void clearError() {
    state = state.copyWith(errorMessage: null);
  }

  void clearWarning() {
    state = state.copyWith(warningMessage: null);
  }

  void setStatusMessage(String? message) {
    state = state.copyWith(statusMessage: message);
  }

  void setErrorMessage(String? message) {
    state = state.copyWith(errorMessage: message);
  }

  void setWarningMessage(String? message) {
    state = state.copyWith(warningMessage: message);
  }

  void setCapturing(bool capturing) {
    state = state.copyWith(isCapturing: capturing);
  }

  void setExposing(bool exposing, {DateTime? startTime, double? duration}) {
    state = state.copyWith(
      isExposing: exposing,
      exposureStartTime: startTime,
      currentExposureDuration: duration,
    );
  }

  void addAduMeasurement(double exposure, double adu) {
    final measurement = AduMeasurement(
      exposure: exposure,
      adu: adu,
      timestamp: DateTime.now(),
    );
    state = state.copyWith(aduHistory: [...state.aduHistory, measurement]);
  }

  void clearAduHistory() {
    state = state.copyWith(aduHistory: []);
  }

  /// Publish the frame the preview panel should show.
  ///
  /// Typed on purpose. The panel needs the frame's dimensions to render it, so
  /// bare display bytes are unrenderable and get dropped silently: the largest
  /// element on the wizard then reads "No flat captured yet" for an entire run
  /// while frames land on disk. `lastImageData` is `Object?` on the state (it
  /// is runtime-only and never serialised), so the type is enforced here.
  void setLastImage(String? path, CapturedImageResult? imageData) {
    state = state.copyWith(lastImagePath: path, lastImageData: imageData);
  }

  /// Internal run-progress update: advances the "current filter" as the run
  /// loop walks its queue. Unguarded on purpose — the run OWNS this while it
  /// holds the busy latch. User-facing selection goes through [selectQuickFilter]
  /// instead, so guarding one does not stall the other.
  void setCurrentFilterIndex(int index) {
    state = state.copyWith(currentFilterIndex: index);
  }

  /// User-facing quick-capture filter selection (the Quick tab dropdown).
  ///
  /// No-op while a capture run holds the busy latch: the run captured its target
  /// filter at start and drives [setCurrentFilterIndex] itself for progress, so
  /// a user change mid-run would repoint the capture. Mirrors [toggleFilter]'s
  /// guard.
  void selectQuickFilter(int index) {
    if (_captureActive) return;
    if (index < 0 || index >= state.filterSettings.length) return;
    state = state.copyWith(currentFilterIndex: index);
  }

  void setCurrentFrameIndex(int index) {
    state = state.copyWith(currentFrameIndex: index);
  }

  void updateFilterStatus(int index, FilterCalibrationStatus status) {
    if (index < 0 || index >= state.filterSettings.length) return;

    final updated = [...state.filterSettings];
    updated[index] = updated[index].copyWith(status: status);
    state = state.copyWith(filterSettings: updated);
  }

  void updateFilterCalibration(int index, double exposure, double adu) {
    if (index < 0 || index >= state.filterSettings.length) return;

    final updated = [...state.filterSettings];
    updated[index] = updated[index].copyWith(
      calibratedExposure: exposure,
      currentAdu: adu,
    );
    state = state.copyWith(filterSettings: updated);
  }

  /// Record what a panel search chose for a filter, or why it could not.
  void updateFilterPanelResult(int index, {int? brightness, String? note}) {
    if (index < 0 || index >= state.filterSettings.length) return;

    final updated = [...state.filterSettings];
    updated[index] = updated[index].copyWith(
      panelBrightness: brightness,
      note: note,
    );
    state = state.copyWith(filterSettings: updated);
  }

  void incrementFilterCapturedCount(int index) {
    if (index < 0 || index >= state.filterSettings.length) return;

    final updated = [...state.filterSettings];
    updated[index] = updated[index].copyWith(
      capturedCount: updated[index].capturedCount + 1,
    );
    state = state.copyWith(filterSettings: updated);
  }
}

/// Flat-history suggestions for one filter.
typedef _FlatSuggestion = ({
  double? exposure,
  int? panelBrightness,
  double? panelExposure,
});
