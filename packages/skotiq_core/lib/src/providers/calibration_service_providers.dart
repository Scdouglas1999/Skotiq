import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/network_backend.dart';
import '../database/daos/settings_dao.dart';
import '../models/backend/host_mutation_event.dart';
import '../utils/logging_service.dart';
import 'async_scope.dart';
import 'linked_host.dart';
import 'backend_provider.dart';
import 'calibration/auto_calibration_notice.dart';
import 'dark_library_provider.dart';
import 'host_role.dart';
import 'database_provider.dart';
import 'logging_service_provider.dart';
import '../services/calibration/calibration_tools.dart';
import '../services/calibration_service.dart';

/// The imaging host's calibration libraries: this process's, or the linked
/// host's.
final calibrationToolsProvider = hostRoleProvider<CalibrationTools>(
  here: (ref) => LocalCalibrationTools(
    darkLibrary: () => ref.read(darkLibraryServiceProvider),
    tolerances: () => ref.read(darkLibraryMatchTolerancesProvider),
    flats: () => ref.read(flatLibraryDaoProvider).getAllEntries(),
    logger: ref.read(loggingServiceProvider),
  ),
  linked: (ref, host) => LinkedCalibrationTools(
    host.calibrationTools,
    logger: ref.read(loggingServiceProvider),
  ),
);

final calibrationServiceProvider = Provider<CalibrationService>((ref) {
  ref.watch(backendProvider);
  return CalibrationService(
    host: ref.providerBackendScope(),
    logger: ref.read(loggingServiceProvider),
    tools: ref.watch(calibrationToolsProvider),
  );
});

/// Provider for calibration settings, loaded from app settings.
final calibrationSettingsProvider =
    StateNotifierProvider<CalibrationSettingsNotifier, CalibrationSettings>((
      ref,
    ) {
      return CalibrationSettingsNotifier(
        ref,
        remote: ref.watch(linkedHostCalibrationToolsProvider),
      );
    });

/// Captured lights kept uncalibrated while auto-calibration is on. A change to
/// the calibration settings may remove the cause, so it ends the notice; the
/// next frame says whether it did.
final autoCalibrationNoticeProvider =
    StateNotifierProvider<AutoCalibrationNotice, UncalibratedFrames?>((ref) {
      final notice = AutoCalibrationNotice();
      ref.listen(calibrationSettingsProvider, (_, _) => notice.resolved());
      return notice;
    });

/// Manages calibration settings with persistence via app settings.
class CalibrationSettingsNotifier extends StateNotifier<CalibrationSettings> {
  final Ref _ref;
  final HostCalibrationTools? _remote;

  ProviderSubscription? _settingsSub;
  StreamSubscription? _remoteEventSub;
  Future<void>? _remoteLoad;

  CalibrationSettingsNotifier(this._ref, {HostCalibrationTools? remote})
    : _remote = remote,
      super(
        remote == null
            ? const CalibrationSettings()
            : const CalibrationSettings(isLoading: true),
      ) {
    if (remote != null) {
      _remoteEventSub = remote.eventStream.listen(
        (event) {
          if (event.eventType != hostStateChangedEventType ||
              event.data['entityType'] != HostMutationEntity.settings ||
              event.data['namespace'] != 'calibration') {
            return;
          }
          _remoteLoad = _loadRemote(showLoading: false);
        },
        onError: (Object error, StackTrace stackTrace) {
          Log.error(
            'Calibration settings event stream failed: $error',
            source: 'CalibrationSettings',
            error: error,
            stackTrace: stackTrace,
          );
        },
      );
      _remoteLoad = _loadRemote(showLoading: true);
      return;
    }

    _settingsSub = _ref.listen<AsyncValue<Map<String, String>>>(
      allSettingsProvider,
      (_, next) => next.whenData(_applyLoadedSettings),
      fireImmediately: true,
    );
  }

  void _applyLoadedSettings(Map<String, String> settings) {
    state = CalibrationSettings.fromRows(settings);
  }

  Future<void> _loadRemote({required bool showLoading}) async {
    final remote = _remote!;
    if (showLoading) {
      state = state.copyWith(isLoading: true, loadError: null);
    }
    try {
      final snapshot = CalibrationSettings.fromRemoteJson(
        await remote.getCalibrationSettings(),
      );
      if (!mounted) return;
      state = snapshot;
    } catch (error, stackTrace) {
      if (!mounted) return;
      state = state.copyWith(isLoading: false, loadError: error);
      Log.error(
        'Could not load calibration settings from imaging host: $error',
        source: 'CalibrationSettings',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  void dispose() {
    _settingsSub?.close();
    unawaited(_remoteEventSub?.cancel());
    super.dispose();
  }

  /// Save [value] for [field]: on the imaging host when this app is linked
  /// to one, in this computer's settings otherwise.
  Future<void> set<T>(CalibrationField<T> field, T value) async {
    if (_remote != null) {
      await _saveRemote({
        field.wire: value,
      }, (current) => field.withValue(current, value));
      return;
    }
    state = field.withValue(state, value);
    await _ref.read(settingsDaoProvider).write(field.setting, value);
  }

  Future<void> setAutoCalibrate(bool enabled) =>
      set(CalibrationField.autoCalibrate, enabled);

  Future<void> setMasterFlatPath(String? path) =>
      set(CalibrationField.masterFlatPath, path);

  Future<void> setMasterBiasPath(String? path) =>
      set(CalibrationField.masterBiasPath, path);

  Future<void> setAutoDarkFromLibrary(bool enabled) =>
      set(CalibrationField.autoDarkFromLibrary, enabled);

  Future<void> setAutoFlatFromLibrary(bool enabled) =>
      set(CalibrationField.autoFlatFromLibrary, enabled);

  Future<void> setManualDarkPath(String? path) =>
      set(CalibrationField.manualDarkPath, path);

  Future<void> _saveRemote(
    Map<String, dynamic> patch,
    CalibrationSettings Function(CalibrationSettings current) applyPatch,
  ) async {
    await _remoteLoad;
    final loadError = state.loadError;
    if (loadError != null) {
      throw StateError(
        'Calibration settings are unavailable from the imaging host: '
        '$loadError',
      );
    }
    await _remote!.updateCalibrationSettings(patch);
    if (!mounted) return;
    state = applyPatch(state).copyWith(isLoading: false, loadError: null);
  }
}
