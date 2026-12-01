import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/dark_library_dao.dart';
import '../database/daos/settings_dao.dart';
import '../database/database.dart';
import '../models/calibration/dark_library_match_tolerances.dart';
import 'package:skotiq_remote_protocol/wire.dart' show parseWireTime;
import 'package:skotiq_remote_protocol/wire_models.dart';
import 'host_role.dart';
import '../errors/error_text.dart';
import '../services/calibration_service.dart';
import '../services/dark_library_service.dart';
import '../settings/store_settings.dart';
import '../utils/resilient_poll_stream.dart';
import '../backend/remote_host.dart';
import 'database_provider.dart';
import 'calibration_master_builder_provider.dart';
import 'calibration_service_providers.dart';
import '../utils/logging_service.dart';

final darkLibraryDaoProvider = Provider<DarkLibraryDao>((ref) {
  return ref.watch(databaseProvider).darkLibraryDao;
});

final darkLibraryServiceProvider = Provider<DarkLibraryService>((ref) {
  return DarkLibraryService(
    ref.watch(darkLibraryDaoProvider),
    buildMaster: ref.watch(calibrationMasterBuildProvider),
  );
});

/// Reads every dark and bias of the imaging host's library once, for a plan's
/// coverage check; null when the library cannot be read from here.
final darkLibraryEntriesReadProvider =
    hostRoleProvider<Future<List<DarkLibraryEntry>?> Function()>(
      here: (ref) => ref.watch(darkLibraryDaoProvider).getAllEntries,
      linked: (ref, host) =>
          () => _readHostDarkLibrary(host.calibrationFrames),
    );

/// Rows per page of the host's paginated dark-library read (its largest).
const _hostDarkLibraryPage = 1000;

/// The host's whole library, page by page, or null when a page fails: a
/// library read in part would report darks the host has as missing.
Future<List<DarkLibraryEntry>?> _readHostDarkLibrary(
  HostCalibrationFrames frames,
) async {
  final entries = <DarkLibraryEntry>[];
  try {
    while (true) {
      final page = await frames.listDarkLibraryPage(
        limit: _hostDarkLibraryPage,
        offset: entries.length,
      );
      final items = page['items'];
      final total = page['total'];
      if (items is! List || total is! int) {
        throw const FormatException('dark-library page without items or total');
      }
      for (final item in items) {
        entries.add(
          darkLibraryEntryFromHostRow(Map<String, dynamic>.from(item as Map)),
        );
      }
      if (items.isEmpty || entries.length >= total) return entries;
    }
  } catch (error, stackTrace) {
    Log.warning(
      'The imaging host\'s dark library could not be read; '
      'dark coverage is not checked',
      source: 'DarkLibraryProvider',
      error: error,
      stackTrace: stackTrace,
    );
    return null;
  }
}

/// One row of the host's `GET /api/db/dark-library`.
DarkLibraryEntry darkLibraryEntryFromHostRow(Map<String, dynamic> row) =>
    DarkLibraryEntry(
      id: row['id'] as int,
      filePath: row['filePath'] as String,
      exposureTime: (row['exposureTime'] as num).toDouble(),
      temperature: (row['temperature'] as num?)?.toDouble(),
      gain: row['gain'] as int?,
      offset: row['offset'] as int?,
      binX: row['binX'] as int,
      binY: row['binY'] as int,
      frameType: row['frameType'] as String,
      width: row['width'] as int?,
      height: row['height'] as int?,
      masterDarkPath: row['masterDarkPath'] as String?,
      masterFrameCount: row['masterFrameCount'] as int?,
      createdAt: parseWireTime(row['createdAt'] as String),
    );

/// Reactive stream of all dark library entries (newest first).
///
/// On a linked client the slave's local `dark_library`
/// table is never populated — the user's darks/biases live on the master —
/// so the DAO stream would render empty. That branch polls the host's
/// `GET /api/calibration/darks` (`listDarks()`) and maps each
/// [RemoteDarkLibraryEntry] onto the local [DarkLibraryEntry] shape the
/// settings panel + coverage stats read.
final darkLibraryEntriesProvider = StreamProvider<List<DarkLibraryEntry>>((
  ref,
) {
  return ref.watch(_darkLibraryReadsProvider).watchEntries();
});

/// Reads of the dark library: this machine's table, or the linked host's.
typedef _DarkLibraryReads = ({
  Stream<List<DarkLibraryEntry>> Function() watchEntries,
  Future<DarkLibraryStats> Function(List<DarkLibraryEntry> entries) stats,
  Future<DarkLibrarySettingsSnapshot> Function(Ref ref) settings,
});

final _darkLibraryReadsProvider = hostRoleProvider<_DarkLibraryReads>(
  here: (ref) {
    final dao = ref.watch(darkLibraryDaoProvider);
    return (
      watchEntries: dao.watchAllEntries,
      stats: (_) => dao.getStats(),
      settings: (ref) async => DarkLibrarySettingsSnapshot.fromRows(
        await ref.watch(allSettingsProvider.future),
      ),
    );
  },
  linked: (ref, host) {
    final frames = host.calibrationFrames;
    return (
      watchEntries: () => _pollRemoteDarkEntries(frames),
      stats: (entries) async => _statsFromEntries(entries),
      settings: (_) async => DarkLibrarySettingsSnapshot.fromJson(
        await frames.getDarkLibrarySettings(),
      ),
    );
  },
);

/// Library statistics (refreshes when entries change).
///
/// A linked client derives them from the host's entries; the host asks its
/// own table.
final darkLibraryStatsProvider = FutureProvider<DarkLibraryStats>((ref) async {
  final entries = await ref.watch(darkLibraryEntriesProvider.future);
  return ref.watch(_darkLibraryReadsProvider).stats(entries);
});

/// Polls the host's dark library and emits only on change.
Stream<List<DarkLibraryEntry>> _pollRemoteDarkEntries(
  HostCalibrationFrames remote, {
  Duration interval = const Duration(seconds: 10),
}) => resilientDistinctPoll(
  fetch: () => _fetchRemoteDarkEntries(remote),
  unchanged: listEquals,
  interval: interval,
  onRetainedError: (error, stackTrace) {
    Log.warning(
      'Remote dark-library poll failed; retaining last value',
      source: 'DarkLibraryProvider',
      error: error,
      stackTrace: stackTrace,
    );
  },
);

Future<List<DarkLibraryEntry>> _fetchRemoteDarkEntries(
  HostCalibrationFrames remote,
) async {
  // listDarks() with no filter returns both darks and biases (frameType
  // carried on each row). Order newest-first to match `watchAllEntries()`.
  final rows = await remote.listDarks();
  final mapped = rows.map(_darkEntryFromRemote).toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  return mapped;
}

DarkLibraryEntry _darkEntryFromRemote(RemoteDarkLibraryEntry row) {
  return DarkLibraryEntry(
    id: row.id,
    filePath: row.filePath,
    exposureTime: row.exposureDuration,
    temperature: row.sensorTempC,
    gain: row.gain,
    offset: row.offset,
    binX: row.binX,
    binY: row.binY,
    frameType: row.frameType,
    width: row.width,
    height: row.height,
    masterDarkPath: row.masterPath,
    masterFrameCount: row.frameCount,
    createdAt: row.createdAt,
  );
}

/// Reconstructs [DarkLibraryStats] from a flat entry list so the remote
/// (host-polled) path produces the same counts the local DAO would.
DarkLibraryStats _statsFromEntries(List<DarkLibraryEntry> entries) {
  var darkCount = 0;
  var biasCount = 0;
  var masterCount = 0;
  for (final e in entries) {
    if (e.frameType == 'bias') {
      biasCount++;
    } else {
      darkCount++;
    }
    if (e.masterDarkPath != null) masterCount++;
  }
  return DarkLibraryStats(
    totalEntries: entries.length,
    darkCount: darkCount,
    biasCount: biasCount,
    masterCount: masterCount,
  );
}

/// The operator's tolerances for the dark selection rule, read by every
/// caller of it (live calibration, the Darkroom, coverage).
///
/// A stored tolerance that is not a number, or is negative, throws rather
/// than being clamped or read as the default: a tolerance other than the one
/// the operator stored silently changes which darks match.
final darkLibraryMatchTolerancesProvider = Provider<DarkLibraryMatchTolerances>(
  (ref) {
    final settings = ref.watch(allSettingsProvider);
    return settings.when(
      data: (rows) => DarkLibraryMatchTolerances.validated(
        exposureSecs: StoreSettings.darkExposureTolerance.decodeStrict(
          rows[StoreSettings.darkExposureTolerance.key],
        ),
        temperatureC: StoreSettings.darkTemperatureTolerance.decodeStrict(
          rows[StoreSettings.darkTemperatureTolerance.key],
        ),
      ),
      loading: () => DarkLibraryMatchTolerances.defaults,
      error: (_, __) => DarkLibraryMatchTolerances.defaults,
    );
  },
);

/// The dark library's temperature tolerance once the stored settings have
/// loaded, for work that must not start on the defaults.
Future<double> loadedDarkTemperatureToleranceC(Ref ref) async {
  await ref.read(allSettingsProvider.future);
  return ref.read(darkLibraryMatchTolerancesProvider).temperatureC;
}

class DarkLibrarySettingsSnapshot {
  final bool autoCalibrate;
  final double temperatureTolerance;

  const DarkLibrarySettingsSnapshot({
    required this.autoCalibrate,
    required this.temperatureTolerance,
  });

  factory DarkLibrarySettingsSnapshot.fromJson(Map<String, dynamic> json) {
    final autoCalibrate = json['autoCalibrate'];
    final temperature = (json['temperatureTolerance'] as num?)?.toDouble();
    if (autoCalibrate is! bool ||
        temperature == null ||
        !temperature.isFinite ||
        temperature < 0 ||
        temperature > 20) {
      throw const FormatException(
        'Malformed dark-library settings from imaging host',
      );
    }
    return DarkLibrarySettingsSnapshot(
      autoCalibrate: autoCalibrate,
      temperatureTolerance: temperature,
    );
  }

  /// What the stored [rows] hold.
  factory DarkLibrarySettingsSnapshot.fromRows(Map<String, String> rows) =>
      DarkLibrarySettingsSnapshot(
        autoCalibrate: StoreSettings.calibrationAutoCalibrate.valueIn(rows),
        temperatureTolerance: StoreSettings.darkTemperatureTolerance.valueIn(
          rows,
        ),
      );

  Map<String, dynamic> toJson() => {
    'autoCalibrate': autoCalibrate,
    'temperatureTolerance': temperatureTolerance,
  };
}

final darkLibrarySettingsProvider =
    FutureProvider.autoDispose<DarkLibrarySettingsSnapshot>((ref) async {
      return ref.watch(_darkLibraryReadsProvider).settings(ref);
    });

/// The imaging host's dark library, as it is changed: by its own tables and
/// service here, through the host on a linked client.
abstract interface class DarkLibraryEdits {
  /// Median-combines the matching frames into a master at [outputPath] and
  /// answers how many went in: null when the host did not say.
  /// [onCombining] reports the count before a local stack starts. Throws
  /// [DarkMasterTooFewFrames] when fewer than two match.
  Future<int?> createMaster({
    required double exposureTime,
    required int gain,
    required int offset,
    required int binX,
    required int binY,
    required String frameType,
    required String outputPath,
    void Function(int frames)? onCombining,
  });

  /// Removes the entries whose files are gone and answers how many.
  Future<int> cleanOrphans();

  Future<void> deleteEntry(int id, {required bool deleteFile});

  /// Removes every entry and answers how many there were.
  Future<int> clearLibrary({required bool deleteFiles});

  /// Removes [group]'s entries and answers how many.
  Future<int> deleteGroup(DarkGroupKey group, {required bool deleteFiles});

  Future<void> setAutoCalibrate(bool enabled);

  Future<void> setTemperatureTolerance(double value);
}

/// Fewer than two frames match a master dark's group.
class DarkMasterTooFewFrames implements Exception {
  const DarkMasterTooFewFrames(this.found);

  final int found;

  @override
  String toString() =>
      'Need at least 2 matching frames to create a master dark. '
      'Found $found.';
}

final darkLibraryEditsProvider = hostRoleProvider<DarkLibraryEdits>(
  here: (ref) => _LocalDarkLibraryEdits(
    ref.watch(darkLibraryServiceProvider),
    calibration: () => ref.read(calibrationSettingsProvider.notifier),
    settings: ref.watch(settingsDaoProvider),
  ),
  linked: (ref, host) => _HostDarkLibraryEdits(host.calibrationFrames),
);

class _LocalDarkLibraryEdits implements DarkLibraryEdits {
  _LocalDarkLibraryEdits(
    this._service, {
    required CalibrationSettingsNotifier Function() calibration,
    required SettingsDao settings,
  }) : _calibration = calibration,
       _settings = settings;

  final DarkLibraryService _service;
  final CalibrationSettingsNotifier Function() _calibration;
  final SettingsDao _settings;

  @override
  Future<int?> createMaster({
    required double exposureTime,
    required int gain,
    required int offset,
    required int binX,
    required int binY,
    required String frameType,
    required String outputPath,
    void Function(int frames)? onCombining,
  }) async {
    final frames = await _service.getMatchingFrames(
      exposureTime: exposureTime,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      frameType: frameType,
    );
    if (frames.length < 2) throw DarkMasterTooFewFrames(frames.length);
    onCombining?.call(frames.length);
    await _service.createMasterDark(frames: frames, outputPath: outputPath);
    return frames.length;
  }

  @override
  Future<int> cleanOrphans() => _service.cleanOrphanedEntries();

  @override
  Future<void> deleteEntry(int id, {required bool deleteFile}) =>
      _service.deleteEntry(id, deleteFile: deleteFile);

  @override
  Future<int> clearLibrary({required bool deleteFiles}) async {
    final removed = (await _service.getAllEntries()).length;
    await _service.clearLibrary(deleteFiles: deleteFiles);
    return removed;
  }

  @override
  Future<int> deleteGroup(
    DarkGroupKey group, {
    required bool deleteFiles,
  }) async {
    final entries = await _service.getEntriesForGroup(group);
    await _service.deleteEntries(
      entries.map((entry) => entry.id).toList(growable: false),
      deleteFile: deleteFiles,
    );
    return entries.length;
  }

  @override
  Future<void> setAutoCalibrate(bool enabled) =>
      _calibration().setAutoCalibrate(enabled);

  @override
  Future<void> setTemperatureTolerance(double value) =>
      _settings.write(StoreSettings.darkTemperatureTolerance, value);
}

class _HostDarkLibraryEdits implements DarkLibraryEdits {
  _HostDarkLibraryEdits(this._host);

  final HostCalibrationFrames _host;

  @override
  Future<int?> createMaster({
    required double exposureTime,
    required int gain,
    required int offset,
    required int binX,
    required int binY,
    required String frameType,
    required String outputPath,
    void Function(int frames)? onCombining,
  }) async {
    final result = await _host.createDarkLibraryMaster(
      exposureTime: exposureTime,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      outputPath: outputPath,
      frameType: frameType,
    );
    return (result['frameCount'] as num?)?.toInt();
  }

  @override
  Future<int> cleanOrphans() => _host.cleanDarkLibraryOrphans();

  @override
  Future<void> deleteEntry(int id, {required bool deleteFile}) =>
      _host.deleteDark(id, deleteFile: deleteFile);

  @override
  Future<int> clearLibrary({required bool deleteFiles}) =>
      _host.clearDarkLibrary(deleteFiles: deleteFiles);

  @override
  Future<int> deleteGroup(DarkGroupKey group, {required bool deleteFiles}) =>
      _host.deleteDarkLibraryGroup(
        exposureTime: group.exposureTime,
        gain: group.gain,
        offset: group.offset,
        binX: group.binX,
        binY: group.binY,
        frameType: group.frameType,
        deleteFiles: deleteFiles,
      );

  @override
  Future<void> setAutoCalibrate(bool enabled) =>
      _host.updateDarkLibrarySettings(autoCalibrate: enabled);

  @override
  Future<void> setTemperatureTolerance(double value) =>
      _host.updateDarkLibrarySettings(temperatureTolerance: value);
}

final darkLibrarySettingsActionsProvider = Provider(
  (ref) => DarkLibrarySettingsActions(ref, ref.watch(darkLibraryEditsProvider)),
);

class DarkLibrarySettingsActions {
  final Ref _ref;
  final DarkLibraryEdits _edits;

  DarkLibrarySettingsActions(this._ref, this._edits);

  Future<void> setAutoCalibrate(bool enabled) async {
    await _edits.setAutoCalibrate(enabled);
    _ref.invalidate(darkLibrarySettingsProvider);
  }

  Future<void> setTemperatureTolerance(double value) async {
    if (!value.isFinite || value < 0 || value > 20) {
      throw ArgumentError.value(value, 'value', 'Must be between 0 and 20°C');
    }
    await _edits.setTemperatureTolerance(value);
    _ref.invalidate(darkLibrarySettingsProvider);
  }
}

/// StateNotifier for managing the dark library UI state.
final darkLibraryNotifierProvider =
    StateNotifierProvider<DarkLibraryNotifier, DarkLibraryUiState>(
      (ref) => DarkLibraryNotifier(ref, ref.watch(darkLibraryEditsProvider)),
    );

/// UI state for the dark library management screen.
enum DarkLibraryMutation {
  createMaster,
  cleanOrphans,
  clearLibrary,
  deleteEntry,
  deleteGroup,
}

const _darkLibraryUnset = Object();

class DarkLibraryUiState {
  final bool isCreatingMaster;
  final DarkLibraryMutation? activeMutation;
  final String? statusMessage;
  final String? errorMessage;
  final int? selectedGroupIndex;

  const DarkLibraryUiState({
    this.isCreatingMaster = false,
    this.activeMutation,
    this.statusMessage,
    this.errorMessage,
    this.selectedGroupIndex,
  });

  bool get isBusy => activeMutation != null;

  DarkLibraryUiState copyWith({
    bool? isCreatingMaster,
    Object? activeMutation = _darkLibraryUnset,
    Object? statusMessage = _darkLibraryUnset,
    Object? errorMessage = _darkLibraryUnset,
    Object? selectedGroupIndex = _darkLibraryUnset,
  }) {
    return DarkLibraryUiState(
      isCreatingMaster: isCreatingMaster ?? this.isCreatingMaster,
      activeMutation: identical(activeMutation, _darkLibraryUnset)
          ? this.activeMutation
          : activeMutation as DarkLibraryMutation?,
      statusMessage: identical(statusMessage, _darkLibraryUnset)
          ? this.statusMessage
          : statusMessage as String?,
      errorMessage: identical(errorMessage, _darkLibraryUnset)
          ? this.errorMessage
          : errorMessage as String?,
      selectedGroupIndex: identical(selectedGroupIndex, _darkLibraryUnset)
          ? this.selectedGroupIndex
          : selectedGroupIndex as int?,
    );
  }
}

class DarkLibraryNotifier extends StateNotifier<DarkLibraryUiState> {
  final Ref ref;
  final DarkLibraryEdits _edits;

  DarkLibraryNotifier(this.ref, this._edits)
    : super(const DarkLibraryUiState());

  void _refreshLibrary() {
    if (!mounted) return;
    // Entries are the canonical stream. Stats and groups watch it and rebuild
    // transitively, so invalidating all five providers would launch redundant
    // host polls after every mutation.
    ref.invalidate(darkLibraryEntriesProvider);
  }

  bool _startMutation(DarkLibraryMutation mutation, String status) {
    if (!mounted || state.isBusy) return false;
    state = state.copyWith(
      activeMutation: mutation,
      isCreatingMaster: mutation == DarkLibraryMutation.createMaster,
      statusMessage: status,
      errorMessage: null,
    );
    return true;
  }

  void _finishMutation({String? status, String? error}) {
    if (!mounted) return;
    state = state.copyWith(
      activeMutation: null,
      isCreatingMaster: false,
      statusMessage: status,
      errorMessage: error,
    );
  }

  /// Create a master dark from all raw frames matching the given parameters.
  Future<void> createMasterDark({
    required double exposureTime,
    required int gain,
    required int offset,
    required int binX,
    required int binY,
    required String outputPath,
    String frameType = 'dark',
  }) async {
    if (!_startMutation(
      DarkLibraryMutation.createMaster,
      'Finding matching frames...',
    )) {
      return;
    }

    try {
      // Null when the imaging host completed the stack but did not report how
      // many frames went into it. The count is only ever a reported number, so
      // it stays absent rather than becoming a fabricated "0 frames".
      final frameCount = await _edits.createMaster(
        exposureTime: exposureTime,
        gain: gain,
        offset: offset,
        binX: binX,
        binY: binY,
        frameType: frameType,
        outputPath: outputPath,
        onCombining: (frames) {
          if (!mounted) return;
          state = state.copyWith(
            statusMessage: 'Median-combining $frames frames...',
          );
        },
      );

      if (!mounted) return;
      _refreshLibrary();
      _finishMutation(
        status: frameCount != null
            ? 'Master dark created from $frameCount frames.'
            : 'Master dark created.',
      );
    } on DarkMasterTooFewFrames catch (e) {
      _finishMutation(error: '$e');
    } catch (e) {
      _finishMutation(
        error: 'Failed to create master dark: ${userFacingError(e)}',
      );
    }
  }

  /// Clean up orphaned entries where files have been deleted from disk.
  Future<void> cleanOrphans() async {
    if (!_startMutation(
      DarkLibraryMutation.cleanOrphans,
      'Scanning for orphaned entries...',
    )) {
      return;
    }

    try {
      final removed = await _edits.cleanOrphans();
      if (!mounted) return;
      _refreshLibrary();
      _finishMutation(
        status: removed > 0
            ? 'Removed $removed orphaned entries.'
            : 'No orphaned entries found.',
      );
    } catch (e) {
      _finishMutation(error: 'Failed to clean orphans: ${userFacingError(e)}');
    }
  }

  Future<void> deleteEntry(int id, {bool deleteFile = false}) async {
    if (!_startMutation(
      DarkLibraryMutation.deleteEntry,
      'Deleting library entry...',
    )) {
      return;
    }
    try {
      await _edits.deleteEntry(id, deleteFile: deleteFile);
      if (!mounted) return;
      _refreshLibrary();
      _finishMutation(status: 'Entry deleted.');
    } catch (e) {
      _finishMutation(error: 'Failed to delete entry: ${userFacingError(e)}');
    }
  }

  Future<void> clearLibrary({bool deleteFiles = false}) async {
    if (!_startMutation(
      DarkLibraryMutation.clearLibrary,
      'Clearing library...',
    )) {
      return;
    }

    try {
      final removed = await _edits.clearLibrary(deleteFiles: deleteFiles);
      if (!mounted) return;
      _refreshLibrary();
      _finishMutation(status: 'Library cleared ($removed entries removed).');
    } catch (e) {
      _finishMutation(error: 'Failed to clear library: ${userFacingError(e)}');
    }
  }

  Future<int> deleteGroup(
    DarkGroupKey group, {
    bool deleteFiles = false,
  }) async {
    if (!_startMutation(
      DarkLibraryMutation.deleteGroup,
      'Deleting dark-library group...',
    )) {
      throw StateError('Another dark-library operation is already running');
    }
    try {
      final removed = await _edits.deleteGroup(group, deleteFiles: deleteFiles);
      if (!mounted) return removed;
      _refreshLibrary();
      _finishMutation(status: 'Deleted $removed entries.');
      return removed;
    } catch (error) {
      if (!mounted) rethrow;
      _finishMutation(
        error: 'Failed to delete group: ${userFacingError(error)}',
      );
      rethrow;
    }
  }

  void selectGroup(int? index) {
    state = state.copyWith(selectedGroupIndex: index);
  }

  void clearError() {
    state = state.copyWith(errorMessage: null);
  }

  void clearStatus() {
    state = state.copyWith(statusMessage: null);
  }
}
