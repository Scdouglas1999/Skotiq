// The update state machine: one per process, over the one [UpdateService].
//
// `UpdateService` is bound to the host filesystem (the install directory, the
// staging directory, the on-disk `ready.json` marker) and to
// `Process.start(updater.exe)` for apply. The REST handlers and the windows
// both depend on this surface, so their tests can pass a fake that records
// calls and drives the streams without touching disk.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/update_manifest.dart';
import 'android_installer.dart';
import 'update_downloader.dart' show DownloadCanceledException;
import 'update_service.dart';

/// The GitHub project shipped builds read releases from.
const String kSkotiqReleaseOwner = 'Scdouglas1999';
const String kSkotiqReleaseRepo = 'Skotiq';

/// The states of an update, from check to install. There is one of these per
/// process: the REST surface reports it as is, and the windows show it through
/// `UpdateNotifier`, which adds only what a prompt needs (skipped and deferred
/// versions).
enum UpdateLifecycleState {
  /// No update activity in progress.
  idle,

  /// A newer build was found and its verified manifest is cached in memory,
  /// so Download is a valid next action.
  available,

  /// `checkForUpdate` is in flight against the configured server.
  checking,

  /// `downloadUpdate` has started; bytes are streaming to the staging dir.
  downloading,

  /// Bytes are on disk and the manifest signature + per-file hashes are
  /// being verified before we promote to `staged`.
  verifying,

  /// Cancellation was requested, but the underlying future is still
  /// unwinding. A second update operation must not start in this window.
  canceling,

  /// A verified update is staged and ready to apply.
  staged,

  /// Apply has been initiated; the host process is about to restart.
  installing,

  /// Last operation failed; check [UpdateControllerStatus.lastError].
  failed,
}

/// Wire-friendly name for [UpdateLifecycleState], used by both the JSON
/// response builder and the event payload. The update status route is read
/// across versions, and 9.6 and older read [UpdateLifecycleState.canceling]
/// as `cancelling`, so the wire keeps that spelling.
extension UpdateLifecycleStateX on UpdateLifecycleState {
  String get wireName =>
      this == UpdateLifecycleState.canceling ? 'cancelling' : name;
}

/// Snapshot exposed via `GET /api/system/update/status`. Immutable — the
/// controller rebuilds this on every state transition.
class UpdateControllerStatus {
  final UpdateLifecycleState state;
  final String? availableVersion;
  final int? availableBuildNumber;
  final bool requiresManualUpgrade;
  final String? stagedVersion;
  final DateTime? stagedAt;

  /// Download progress as a percentage in `[0, 100]`, or null outside the
  /// downloading / staging phases.
  final double? progressPct;
  final String? message;
  final String? lastError;

  const UpdateControllerStatus({
    required this.state,
    this.availableVersion,
    this.availableBuildNumber,
    this.requiresManualUpgrade = false,
    this.stagedVersion,
    this.stagedAt,
    this.progressPct,
    this.message,
    this.lastError,
  });

  Map<String, Object?> toJson() => {
    'state': state.wireName,
    if (availableVersion != null) 'availableVersion': availableVersion,
    if (availableBuildNumber != null)
      'availableBuildNumber': availableBuildNumber,
    if (requiresManualUpgrade) 'requiresManualUpgrade': true,
    if (stagedVersion != null) 'stagedVersion': stagedVersion,
    if (stagedAt != null) 'stagedAt': stagedAt!.toUtc().toIso8601String(),
    if (progressPct != null) 'progressPct': progressPct,
    if (message != null) 'message': message,
    if (lastError != null) 'lastError': lastError,
  };
}

/// Snapshot of a staged but-not-applied update exposed via
/// `GET /api/system/update/staged`. Built from the on-disk `ready.json`
/// marker + the persisted manifest.
class StagedUpdateInfo {
  final String stagedVersion;
  final int stagedBuildNumber;
  final DateTime stagedAt;
  final String? manifestHash;
  final int fileCount;
  final int totalBytes;
  final String? sourceUrl;
  final Map<String, String> expectedHashes;

  const StagedUpdateInfo({
    required this.stagedVersion,
    required this.stagedBuildNumber,
    required this.stagedAt,
    required this.fileCount,
    required this.totalBytes,
    required this.expectedHashes,
    this.manifestHash,
    this.sourceUrl,
  });

  Map<String, Object?> toJson() => {
    'stagedVersion': stagedVersion,
    'stagedBuildNumber': stagedBuildNumber,
    'stagedAt': stagedAt.toUtc().toIso8601String(),
    if (manifestHash != null) 'manifestHash': manifestHash,
    'fileCount': fileCount,
    'totalBytes': totalBytes,
    if (sourceUrl != null) 'sourceUrl': sourceUrl,
    'expectedHashes': expectedHashes,
  };
}

/// Result of `POST /api/system/update/check`. The check job resolves to
/// this payload when complete.
class UpdateCheckOutcome {
  final bool available;
  final String? latestVersion;
  final int? latestBuildNumber;
  final String? releaseNotes;
  final String? downloadUrl;
  final int? downloadSize;
  final String? signature;
  final bool isPrerelease;
  final bool requiresManualUpgrade;

  const UpdateCheckOutcome({
    required this.available,
    this.latestVersion,
    this.latestBuildNumber,
    this.releaseNotes,
    this.downloadUrl,
    this.downloadSize,
    this.signature,
    this.isPrerelease = false,
    this.requiresManualUpgrade = false,
  });

  Map<String, Object?> toJson() => {
    'available': available,
    if (latestVersion != null) 'latestVersion': latestVersion,
    if (latestBuildNumber != null) 'latestBuildNumber': latestBuildNumber,
    if (releaseNotes != null) 'releaseNotes': releaseNotes,
    if (downloadUrl != null) 'downloadUrl': downloadUrl,
    if (downloadSize != null) 'downloadSize': downloadSize,
    if (signature != null) 'signature': signature,
    'isPrerelease': isPrerelease,
    if (requiresManualUpgrade) 'requiresManualUpgrade': requiresManualUpgrade,
  };
}

/// Typed event broadcast by [UpdateController.events]. The headless API
/// server translates each variant into a `SkotiqEvent` with
/// `category: EventCategory.system`; the eventType is the variant name.
sealed class UpdateEvent {
  const UpdateEvent();

  /// Discriminator used as `SkotiqEvent.eventType`.
  String get type;

  /// Data payload merged into `SkotiqEvent.data`.
  Map<String, Object?> get data;
}

class UpdateAvailableEvent extends UpdateEvent {
  final String currentVersion;
  final String latestVersion;
  final String? downloadUrl;
  final String? releaseNotes;
  final int? downloadSize;

  const UpdateAvailableEvent({
    required this.currentVersion,
    required this.latestVersion,
    this.downloadUrl,
    this.releaseNotes,
    this.downloadSize,
  });

  @override
  String get type => 'UpdateAvailable';

  @override
  Map<String, Object?> get data => {
    'currentVersion': currentVersion,
    'latestVersion': latestVersion,
    if (downloadUrl != null) 'downloadUrl': downloadUrl,
    if (releaseNotes != null) 'releaseNotes': releaseNotes,
    if (downloadSize != null) 'downloadSize': downloadSize,
  };
}

class UpdateDownloadStartedEvent extends UpdateEvent {
  final String jobId;
  final String version;
  final int totalBytes;

  const UpdateDownloadStartedEvent({
    required this.jobId,
    required this.version,
    required this.totalBytes,
  });

  @override
  String get type => 'UpdateDownloadStarted';

  @override
  Map<String, Object?> get data => {
    'jobId': jobId,
    'version': version,
    'totalBytes': totalBytes,
  };
}

class UpdateDownloadProgressEvent extends UpdateEvent {
  final String jobId;
  final int downloadedBytes;
  final int totalBytes;

  /// Download progress as a fraction in `[0, 1]`.
  final double pct;

  const UpdateDownloadProgressEvent({
    required this.jobId,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.pct,
  });

  @override
  String get type => 'UpdateDownloadProgress';

  @override
  Map<String, Object?> get data => {
    'jobId': jobId,
    'downloadedBytes': downloadedBytes,
    'totalBytes': totalBytes,
    'pct': pct,
  };
}

class UpdateDownloadCompleteEvent extends UpdateEvent {
  final String jobId;
  final String stagedPath;
  final String version;

  const UpdateDownloadCompleteEvent({
    required this.jobId,
    required this.stagedPath,
    required this.version,
  });

  @override
  String get type => 'UpdateDownloadComplete';

  @override
  Map<String, Object?> get data => {
    'jobId': jobId,
    'stagedPath': stagedPath,
    'version': version,
  };
}

class UpdateVerificationFailedEvent extends UpdateEvent {
  final String jobId;
  final String reason;
  final String? expectedHash;
  final String? actualHash;

  const UpdateVerificationFailedEvent({
    required this.jobId,
    required this.reason,
    this.expectedHash,
    this.actualHash,
  });

  @override
  String get type => 'UpdateVerificationFailed';

  @override
  Map<String, Object?> get data => {
    'jobId': jobId,
    'reason': reason,
    if (expectedHash != null) 'expectedHash': expectedHash,
    if (actualHash != null) 'actualHash': actualHash,
  };
}

class UpdateApplyStartedEvent extends UpdateEvent {
  final String jobId;
  final String version;

  const UpdateApplyStartedEvent({required this.jobId, required this.version});

  @override
  String get type => 'UpdateApplyStarted';

  @override
  Map<String, Object?> get data => {'jobId': jobId, 'version': version};
}

class UpdateAppliedEvent extends UpdateEvent {
  final String fromVersion;
  final String toVersion;
  final bool restartRequired;

  const UpdateAppliedEvent({
    required this.fromVersion,
    required this.toVersion,
    this.restartRequired = true,
  });

  @override
  String get type => 'UpdateApplied';

  @override
  Map<String, Object?> get data => {
    'fromVersion': fromVersion,
    'toVersion': toVersion,
    'restartRequired': restartRequired,
  };
}

class UpdateFailedEvent extends UpdateEvent {
  final String? jobId;
  final String phase;
  final String error;

  const UpdateFailedEvent({
    required this.phase,
    required this.error,
    this.jobId,
  });

  @override
  String get type => 'UpdateFailed';

  @override
  Map<String, Object?> get data => {
    if (jobId != null) 'jobId': jobId,
    'phase': phase,
    'error': error,
  };
}

/// The one owner of the [UpdateService] in a process and the one state
/// machine for checking, downloading, receiving a pushed update, and applying.
///
/// The REST handlers call it directly; the windows go through
/// `UpdateNotifier`. Every transition is published on [statusChanges] and the
/// client-facing ones also as typed [UpdateEvent]s on [events].
class UpdateController {
  /// Builds the controller a shipped build uses.
  ///
  /// An explicit update server wins: that is how an appliance is pointed at a
  /// private build host, and how the OTA tests drive a loopback mock. With
  /// none set, the source is the project's GitHub releases. `SKOTIQ_UPDATE_SERVER`
  /// and `SKOTIQ_UPDATE_CHANNEL` are read here and nowhere else.
  factory UpdateController.forApp({
    required String currentVersion,
    required int currentBuildNumber,
    required Future<Directory> Function() dataDirectory,
    Future<void> Function()? applySafetyCheck,
    UpdateService? service,
    String? serverUrl,
    String channel = 'stable',
    Map<String, String>? environment,
  }) {
    final env = environment ?? Platform.environment;
    final envUrl = env['SKOTIQ_UPDATE_SERVER']?.trim() ?? '';
    final resolvedUrl = (serverUrl?.trim().isNotEmpty ?? false)
        ? serverUrl!.trim()
        : envUrl;
    final envChannel = env['SKOTIQ_UPDATE_CHANNEL']?.trim() ?? '';
    final resolvedChannel = envChannel.isNotEmpty ? envChannel : channel;

    final updateService =
        service ??
        UpdateService(
          currentVersion: currentVersion,
          currentBuildNumber: currentBuildNumber,
          applicationSupportDirectoryProvider: dataDirectory,
        );
    if (resolvedUrl.isNotEmpty) {
      updateService.configure(serverUrl: resolvedUrl, channel: resolvedChannel);
    } else {
      updateService.configureGithubSource(
        owner: kSkotiqReleaseOwner,
        repo: kSkotiqReleaseRepo,
        channel: resolvedChannel,
      );
    }
    return UpdateController(
      service: updateService,
      currentVersion: currentVersion,
      currentBuildNumber: currentBuildNumber,
      stateDirectory: dataDirectory,
      channel: resolvedChannel,
      serverUrl: resolvedUrl.isEmpty ? null : resolvedUrl,
      applySafetyCheck: applySafetyCheck,
    );
  }

  final UpdateService _service;
  final Future<void> Function() _applySafetyCheck;
  final String _currentVersion;
  final int _currentBuildNumber;
  final String _channel;
  final String? _serverUrl;
  final DateTime Function() _now;

  /// Where the controller persists `last_update_check.txt` /
  /// `last_update_applied.txt`. Supplied by the bootstrap (the same
  /// `applicationSupport` directory the service uses for staging).
  final Future<Directory> Function() _stateDir;

  final StreamController<UpdateEvent> _eventsController =
      StreamController<UpdateEvent>.broadcast();
  final StreamController<UpdateControllerStatus> _statusController =
      StreamController<UpdateControllerStatus>.broadcast(sync: true);

  UpdateControllerStatus _status = const UpdateControllerStatus(
    state: UpdateLifecycleState.idle,
  );
  DateTime? _lastUpdateCheck;
  DateTime? _lastUpdateApplied;

  /// Cached manifest from the most recent [checkForUpdates] call.
  /// Reused by [downloadAndStage] so we don't have to re-fetch the
  /// manifest between check and download (and so a manifest signature
  /// is only verified once).
  UpdateManifest? _lastManifest;
  bool _lastOfferRequiresManualUpgrade = false;

  /// What the most recent completed check answered, with the release notes
  /// and the reason when there is nothing to install.
  UpdateCheckResult? _lastCheckResult;

  /// The update on disk waiting to be applied, and the manifest it came from.
  StagedUpdate? _staged;
  UpdateManifest? _stagedManifest;

  int _downloadedBytes = 0;
  int _totalBytes = 0;
  Future<void>? _bootstrap;

  /// Monotonic counter bumped by [abortInFlight]. An in-flight
  /// [checkForUpdates] captures this on entry and skips its terminal status
  /// writes when it no longer matches, so a check that completes after an
  /// operator abort cannot clobber the aborted status.
  int _opGeneration = 0;
  String? _activeOperation;

  /// [applySafetyCheck] is the host's gate on [applyStagedUpdate]: it throws to
  /// refuse the apply. Omitting it refuses every apply — see
  /// [_denyUnwiredUpdateApply].
  UpdateController({
    required UpdateService service,
    required String currentVersion,
    required int currentBuildNumber,
    required Future<Directory> Function() stateDirectory,
    String channel = 'stable',
    String? serverUrl,
    DateTime Function()? now,
    Future<void> Function()? applySafetyCheck,
  }) : _service = service,
       _applySafetyCheck = applySafetyCheck ?? _denyUnwiredUpdateApply,
       _currentVersion = currentVersion,
       _currentBuildNumber = currentBuildNumber,
       _channel = channel,
       _serverUrl = serverUrl,
       _stateDir = stateDirectory,
       _now = now ?? DateTime.now;

  /// Reads what earlier runs left on disk: the check and apply timestamps, a
  /// pending install to verify, a staged update. Runs once; later calls wait
  /// for the same read. Await it before reading [status].
  Future<void> bootstrap() => _bootstrap ??= _readPersistedState();

  Future<void> _readPersistedState() async {
    _lastUpdateCheck = await _readTimestamp('last_update_check.txt');
    _lastUpdateApplied = await _readTimestamp('last_update_applied.txt');

    // An apply request is only a handoff to the external updater. The first
    // launch of the target build is the earliest point at which Skotiq can
    // truthfully call it applied, so verify the pending marker here and record
    // the timestamp only after that proof succeeds.
    PendingInstallStatus pending;
    try {
      pending = await _service.verifyPendingInstall();
    } on FileSystemException catch (e) {
      // A marker this build cannot read or remove is reported on the status;
      // checks, downloads and the REST surface still work without it.
      pending = PendingInstallStatus.requiresAttention(
        'The pending update marker could not be read: $e',
      );
    }
    if (pending.state == PendingInstallState.verified) {
      _lastUpdateApplied = _now();
      await _writeTimestamp('last_update_applied.txt', _lastUpdateApplied!);
    } else if (pending.state == PendingInstallState.requiresAttention) {
      _status = UpdateControllerStatus(
        state: UpdateLifecycleState.failed,
        message: 'The previous update handoff could not be verified.',
        lastError: pending.message,
      );
    } else if (pending.state == PendingInstallState.rolledBack) {
      _status = UpdateControllerStatus(
        state: UpdateLifecycleState.idle,
        message: pending.message,
      );
    }

    // Surface any existing staged update so `GET /api/system/update/status`
    // shows `staged` immediately on startup (not just after the first
    // check).
    final staged = await _service.getStagedUpdate();
    if (staged != null) {
      _staged = staged;
      _stagedManifest = await _service.readStagedManifest();
      if (_status.state == UpdateLifecycleState.failed) {
        _status = UpdateControllerStatus(
          state: UpdateLifecycleState.failed,
          stagedVersion: staged.version,
          stagedAt: staged.stagedAt,
          message: _status.message,
          lastError: _status.lastError,
        );
      } else {
        _status = UpdateControllerStatus(
          state: UpdateLifecycleState.staged,
          stagedVersion: staged.version,
          stagedAt: staged.stagedAt,
          message: _status.message,
        );
      }
    }
    _updateStatus(_status);
  }

  /// Lifecycle event stream. Replays nothing on subscribe; clients should
  /// pair this with [status] to discover the current snapshot.
  Stream<UpdateEvent> get events => _eventsController.stream;

  /// Current snapshot. Cheap synchronous read; the controller maintains
  /// this in memory and rebuilds on every state transition.
  UpdateControllerStatus get status => _status;

  /// Every new [status], as it is set.
  Stream<UpdateControllerStatus> get statusChanges => _statusController.stream;

  /// The answer of the most recent completed check, or null before one.
  UpdateCheckResult? get lastCheckResult => _lastCheckResult;

  /// The manifest of the update on offer or being downloaded.
  UpdateManifest? get offeredManifest => _lastManifest;

  /// The update on disk waiting to be applied.
  StagedUpdate? get staged => _staged;

  /// The manifest the staged update came from, when it can still be read.
  UpdateManifest? get stagedManifest => _stagedManifest;

  /// Bytes received and expected for the transfer in progress.
  int get downloadedBytes => _downloadedBytes;
  int get totalBytes => _totalBytes;

  /// Whether a check has anywhere to look.
  bool get hasUpdateSource => _service.hasUpdateSource;

  /// A one-shot notice the service queued (a corrupted staging marker it
  /// recovered from, for example), or null.
  UpdateNotice? takePendingNotice() => _service.takePendingNotice();

  /// The version the operator chose never to be offered.
  Future<String?> readSkippedVersion() => _service.readSkippedVersion();
  Future<void> writeSkippedVersion(String? version) =>
      _service.writeSkippedVersion(version);

  /// The running app's version string (e.g. `2.5.0`).
  String get currentVersion => _currentVersion;

  int get currentBuildNumber => _currentBuildNumber;

  /// Configured channel (`stable`, `beta`, ...).
  String get channel => _channel;

  /// Configured update-server URL, or null when the server is not set.
  String? get updateServerUrl => _serverUrl;

  /// Where this controller looks for updates, for logs and status payloads.
  ///
  /// A null [updateServerUrl] no longer means "nothing configured" — it is
  /// the normal state of a build reading GitHub releases — so reporting it as
  /// `unconfigured` would tell an operator OTA was off while it was working.
  String get updateSourceLabel =>
      _serverUrl?.isNotEmpty == true ? _serverUrl! : 'github-releases';

  /// Whether this build can cryptographically authenticate update manifests
  /// (a trusted Ed25519 public key is compiled in and not revoked). False
  /// means OTA is check-only: downloads/applies fail closed. The bootstrap
  /// warns on this so a server-configured build that cannot accept updates
  /// is not silently mistaken for live OTA.
  bool get canAuthenticateUpdates => _service.canAuthenticateUpdates;

  /// True from admission until the active controller future has fully
  /// unwound. Unlike [status], this remains true while an aborted HTTP check
  /// is returning, which lets the REST layer reject a racing second command.
  bool get hasActiveOperation => _activeOperation != null;

  /// Persisted moment of the last successful check, or null when no
  /// check has run during this process lifetime.
  DateTime? get lastUpdateCheck => _lastUpdateCheck;

  /// Persisted moment of the last successfully applied update on this
  /// host, or null. Surfaced by `GET /api/system/version`.
  DateTime? get lastUpdateApplied => _lastUpdateApplied;

  /// Check for updates against the configured server. Emits a
  /// `UpdateAvailable` event if a newer version exists. Honors
  /// [channelOverride] for one-off `?channel=` query params.
  Future<UpdateCheckOutcome> checkForUpdates({String? channelOverride}) async {
    _beginOperation('check');
    final gen = _opGeneration;
    final hasChannelOverride =
        channelOverride != null && channelOverride.isNotEmpty;
    if (hasChannelOverride) {
      _service.setChannel(channelOverride);
    }
    // A fresh check supersedes the prior in-memory offer. This prevents a
    // failed/aborted re-check from downloading a manifest the operator no
    // longer sees on screen.
    _lastManifest = null;
    _lastOfferRequiresManualUpgrade = false;
    _lastCheckResult = null;
    _updateStatus(
      _status = UpdateControllerStatus(
        state: UpdateLifecycleState.checking,
        stagedVersion: _status.stagedVersion,
        stagedAt: _status.stagedAt,
      ),
    );

    try {
      final result = await _service.checkForUpdates();

      // Abort is generation based because the HTTP check itself is not
      // cancelable. Once invalidated, it must have no late cache, timestamp,
      // status, or event side effects; the JobManager will mark the canceled
      // job after this future returns.
      if (gen != _opGeneration) {
        return const UpdateCheckOutcome(available: false);
      }
      _lastManifest = result.manifest;
      _lastOfferRequiresManualUpgrade = result.requiresManualUpgrade;
      _lastCheckResult = result;
      _lastUpdateCheck = _now();
      await _writeTimestamp('last_update_check.txt', _lastUpdateCheck!);

      if (result.hasUpdate && result.manifest != null) {
        final manifest = result.manifest!;
        if (gen == _opGeneration) {
          _updateStatus(
            UpdateControllerStatus(
              state: _status.stagedVersion != null
                  ? UpdateLifecycleState.staged
                  : UpdateLifecycleState.available,
              availableVersion: manifest.version,
              availableBuildNumber: manifest.buildNumber,
              requiresManualUpgrade: result.requiresManualUpgrade,
              stagedVersion: _status.stagedVersion,
              stagedAt: _status.stagedAt,
              message:
                  'Update ${manifest.version}+${manifest.buildNumber} available',
            ),
          );
        }
        _eventsController.add(
          UpdateAvailableEvent(
            currentVersion: _currentVersion,
            latestVersion: manifest.version,
            downloadUrl: manifest.downloadUrl,
            releaseNotes: result.releaseNotes,
            downloadSize: manifest.compressedSize,
          ),
        );
        return UpdateCheckOutcome(
          available: true,
          latestVersion: manifest.version,
          latestBuildNumber: manifest.buildNumber,
          releaseNotes: result.releaseNotes,
          downloadUrl: manifest.downloadUrl,
          downloadSize: manifest.compressedSize,
          signature: manifest.signature,
          requiresManualUpgrade: result.requiresManualUpgrade,
        );
      }

      if (gen == _opGeneration) {
        _updateStatus(
          UpdateControllerStatus(
            state: _status.stagedVersion != null
                ? UpdateLifecycleState.staged
                : UpdateLifecycleState.idle,
            stagedVersion: _status.stagedVersion,
            stagedAt: _status.stagedAt,
          ),
        );
      }
      return const UpdateCheckOutcome(available: false);
    } catch (e) {
      if (gen != _opGeneration) {
        return const UpdateCheckOutcome(available: false);
      }
      _updateStatus(
        UpdateControllerStatus(
          state: UpdateLifecycleState.failed,
          stagedVersion: _status.stagedVersion,
          stagedAt: _status.stagedAt,
          lastError: e.toString(),
        ),
      );
      _eventsController.add(
        UpdateFailedEvent(phase: 'check', error: e.toString()),
      );
      rethrow;
    } finally {
      // A channelOverride is explicitly one-shot. Restore the controller's
      // configured channel even when the request fails or is aborted so a
      // later ordinary check cannot silently keep using beta/nightly.
      if (hasChannelOverride) {
        _service.setChannel(_channel);
      }
      _endOperation('check');
      _settleCancellation();
    }
  }

  /// Download + stage the most recently checked available update.
  /// [jobId] is the JobManager id so the controller can stamp progress
  /// events with the same handle the client polls.
  Future<void> downloadAndStage({required String jobId}) async {
    final manifest = _lastManifest;
    if (manifest == null) {
      throw StateError('No manifest available; call checkForUpdates first.');
    }
    if (_lastOfferRequiresManualUpgrade) {
      throw UnsupportedError(
        'Update ${manifest.version} requires a manual upgrade and cannot be '
        'downloaded or staged by this Skotiq build.',
      );
    }
    _beginOperation('download');
    final gen = _opGeneration;

    _eventsController.add(
      UpdateDownloadStartedEvent(
        jobId: jobId,
        version: manifest.version,
        totalBytes: manifest.compressedSize,
      ),
    );
    _downloadedBytes = 0;
    _totalBytes = manifest.compressedSize;
    _updateStatus(
      UpdateControllerStatus(
        state: UpdateLifecycleState.downloading,
        progressPct: 0,
        message: 'Downloading ${manifest.version}',
      ),
    );

    try {
      await _service.downloadAndStage(
        manifest,
        onProgress: (downloaded, total, progress) {
          _downloadedBytes = downloaded;
          _totalBytes = total == 0 ? manifest.compressedSize : total;
          _updateStatus(
            UpdateControllerStatus(
              state: UpdateLifecycleState.downloading,
              progressPct: progress * 100,
              message:
                  'Downloading ${manifest.version} (${(progress * 100).toStringAsFixed(1)}%)',
            ),
          );
          _eventsController.add(
            UpdateDownloadProgressEvent(
              jobId: jobId,
              downloadedBytes: downloaded,
              totalBytes: total == 0 ? manifest.compressedSize : total,
              pct: progress,
            ),
          );
        },
        onVerifying: () {
          _updateStatus(
            UpdateControllerStatus(
              state: UpdateLifecycleState.verifying,
              progressPct: 100,
              message: 'Verifying ${manifest.version}',
            ),
          );
        },
      );

      // By the time downloadAndStage returns the staged tree carries a
      // `staged_verified.marker`, so the state can move to staged.
      final staged = await _service.getStagedUpdate();
      if (staged == null) {
        // Defensive: downloadAndStage succeeded but the marker isn't on
        // disk. Surface loudly rather than silently flipping back to
        // idle.
        throw StateError(
          'Download completed but no staged marker was written. The '
          'staging directory may have been wiped concurrently.',
        );
      }
      _staged = staged;
      _stagedManifest = manifest;

      _updateStatus(
        UpdateControllerStatus(
          state: UpdateLifecycleState.staged,
          stagedVersion: staged.version,
          stagedAt: staged.stagedAt,
          progressPct: 100.0,
        ),
      );
      _eventsController.add(
        UpdateDownloadCompleteEvent(
          jobId: jobId,
          stagedPath: staged.extractPath,
          version: staged.version,
        ),
      );
    } catch (e) {
      // A stop the operator asked for is not a failure: no failure event, and
      // the offer or the staged update stays. Any other error is a failure,
      // whatever its text says, and bytes that failed verification always are.
      final badBytes = e is UpdateException && e.isVerificationFailure;
      final stoppedByOperator =
          e is DownloadCanceledException || (gen != _opGeneration && !badBytes);
      if (stoppedByOperator) {
        final manifest = _lastManifest;
        _updateStatus(
          UpdateControllerStatus(
            state: _status.stagedVersion != null
                ? UpdateLifecycleState.staged
                : manifest != null
                ? UpdateLifecycleState.available
                : UpdateLifecycleState.idle,
            availableVersion: manifest?.version,
            availableBuildNumber: manifest?.buildNumber,
            stagedVersion: _status.stagedVersion,
            stagedAt: _status.stagedAt,
            message: 'Download canceled',
          ),
        );
        return;
      }
      _updateStatus(
        UpdateControllerStatus(
          state: UpdateLifecycleState.failed,
          availableVersion: manifest.version,
          availableBuildNumber: manifest.buildNumber,
          lastError: e.toString(),
        ),
      );
      // Verification failures surface as `UpdateVerificationFailed` so
      // the client can distinguish "the bytes were bad" from "the network
      // dropped".
      if (e is UpdateException && e.isVerificationFailure) {
        _eventsController.add(
          UpdateVerificationFailedEvent(jobId: jobId, reason: e.message),
        );
      } else {
        _eventsController.add(
          UpdateFailedEvent(
            jobId: jobId,
            phase: 'download',
            error: e.toString(),
          ),
        );
      }
      rethrow;
    } finally {
      _endOperation('download');
      _settleCancellation();
    }
  }

  /// Apply the staged update. On success the host process restarts (the
  /// returned future MAY never complete because `exit(0)` is called
  /// before the future resolves). Always emits `UpdateApplyStarted`
  /// before invoking the underlying applier.
  Future<void> applyStagedUpdate({required String jobId}) async {
    _beginOperation('apply');
    try {
      final staged = await _service.getStagedUpdate();
      if (staged == null) {
        throw StateError('No staged update available to apply');
      }

      try {
        await _applySafetyCheck();
      } catch (e) {
        _updateStatus(
          UpdateControllerStatus(
            state: UpdateLifecycleState.staged,
            stagedVersion: staged.version,
            stagedAt: staged.stagedAt,
            message: 'Update apply blocked by host safety state',
            lastError: e.toString(),
          ),
        );
        _eventsController.add(
          UpdateFailedEvent(jobId: jobId, phase: 'safety', error: e.toString()),
        );
        rethrow;
      }

      _eventsController.add(
        UpdateApplyStartedEvent(jobId: jobId, version: staged.version),
      );
      _updateStatus(
        UpdateControllerStatus(
          state: UpdateLifecycleState.installing,
          stagedVersion: staged.version,
          stagedAt: staged.stagedAt,
          message: 'Applying ${staged.version}',
        ),
      );

      try {
        final outcome = await _service.applyUpdate();
        // Production normally exits inside applyUpdate after the updater process
        // is launched, so this branch is primarily for embedders/tests where the
        // handoff can return — and for a platform installer, which by design
        // leaves this process running. Never publish `UpdateApplied` before the
        // spawn has at least succeeded; the definitive applied timestamp is
        // written by bootstrap after the new build verifies its
        // pending-install marker.
        _eventsController.add(
          UpdateAppliedEvent(
            fromVersion: _currentVersion,
            toVersion: staged.version,
            // A platform install is not finished when this returns: the OS is
            // still waiting on the user, and nothing here can restart it.
            restartRequired:
                outcome != UpdateApplyOutcome.handedToPlatformInstaller,
          ),
        );
        if (outcome == UpdateApplyOutcome.handedToPlatformInstaller) {
          // Stay staged: if the user declines the system prompt, the verified
          // download is still on disk and Install can be pressed again.
          _updateStatus(
            UpdateControllerStatus(
              state: UpdateLifecycleState.staged,
              stagedVersion: staged.version,
              stagedAt: staged.stagedAt,
            ),
          );
        }
      } on AndroidInstallException catch (e) {
        if (!e.isPermissionDenied) {
          _updateStatus(
            UpdateControllerStatus(
              state: UpdateLifecycleState.failed,
              stagedVersion: staged.version,
              stagedAt: staged.stagedAt,
              lastError: e.toString(),
            ),
          );
          _eventsController.add(
            UpdateFailedEvent(
              jobId: jobId,
              phase: 'apply',
              error: e.toString(),
            ),
          );
          rethrow;
        }
        final opened = await _openInstallPermissionSettings();
        _updateStatus(
          UpdateControllerStatus(
            state: UpdateLifecycleState.staged,
            stagedVersion: staged.version,
            stagedAt: staged.stagedAt,
            message: opened
                ? 'Allow Skotiq to install apps on the screen that just '
                      'opened, then come back and install the update again.'
                : 'Allow Skotiq to install apps (Settings > Apps > Skotiq > '
                      'Install unknown apps), then install the update again.',
          ),
        );
      } catch (e) {
        _updateStatus(
          UpdateControllerStatus(
            state: UpdateLifecycleState.failed,
            stagedVersion: staged.version,
            stagedAt: staged.stagedAt,
            lastError: e.toString(),
          ),
        );
        _eventsController.add(
          UpdateFailedEvent(jobId: jobId, phase: 'apply', error: e.toString()),
        );
        rethrow;
      }
    } finally {
      _endOperation('apply');
    }
  }

  /// Android 8+ keeps "install unknown apps" off for each app until the user
  /// allows it, so the first update on every phone is refused this way. Opens
  /// the screen where it is granted; the update stays staged, and Install
  /// works again once the switch is on.
  Future<bool> _openInstallPermissionSettings() async {
    try {
      await openInstallPermissionSettings();
      return true;
    } on AndroidInstallException {
      return false;
    }
  }

  /// A pushed update was received, verified and staged at [stagingPath].
  void lanUpdateReceived(UpdateManifest manifest, String stagingPath) {
    final stagedAt = _now();
    _staged = StagedUpdate(
      version: manifest.version,
      buildNumber: manifest.buildNumber,
      stagedAt: stagedAt,
      extractPath: stagingPath,
    );
    _stagedManifest = manifest;
    _updateStatus(
      UpdateControllerStatus(
        state: UpdateLifecycleState.staged,
        stagedVersion: manifest.version,
        stagedAt: stagedAt,
        progressPct: 100.0,
      ),
    );
  }

  /// A pushed update was refused or broke off. What is on disk is unchanged,
  /// so the status is too; listeners hear about it as a failed event.
  void lanUpdateFailed(String error) {
    _eventsController.add(
      UpdateFailedEvent(phase: lanUpdatePhase, error: error),
    );
  }

  /// The [UpdateFailedEvent.phase] of a failed LAN update push.
  static const lanUpdatePhase = 'push';

  /// Abort an in-flight check / download. Throws [StateError] when there
  /// is nothing to abort.
  void abortInFlight() {
    final wasDownloading = _status.state == UpdateLifecycleState.downloading;
    final inFlight =
        _status.state == UpdateLifecycleState.checking || wasDownloading;
    if (!inFlight) {
      throw StateError(
        'No update operation is currently in flight '
        '(state=${_status.state.wireName}).',
      );
    }
    if (wasDownloading && !_service.canCancelDownload) {
      throw StateError(
        'The package transfer has completed and verification can no longer be aborted.',
      );
    }
    _opGeneration++;
    _service.cancelDownload();
    final manifest = wasDownloading ? _lastManifest : null;
    _updateStatus(
      UpdateControllerStatus(
        state: UpdateLifecycleState.canceling,
        availableVersion: manifest?.version,
        availableBuildNumber: manifest?.buildNumber,
        requiresManualUpgrade: _lastOfferRequiresManualUpgrade,
        stagedVersion: _status.stagedVersion,
        stagedAt: _status.stagedAt,
        message: 'Waiting for the canceled operation to stop',
      ),
    );
  }

  /// Return the current staged update, or null when no staged update is
  /// present (or the marker was corrupted and discarded).
  Future<StagedUpdateInfo?> stagedUpdate() async {
    final staged = await _service.getStagedUpdate();
    if (staged == null) return null;

    // Try to read the persisted manifest so we can include accurate file
    // counts + expected hashes. The marker file alone doesn't carry
    // that detail, but the manifest does (it's persisted next to
    // ready.json by [persistStagedManifest]).
    final stagingRoot = Directory(p.dirname(staged.extractPath));
    final manifestFile = File(p.join(stagingRoot.path, 'manifest.json'));
    Map<String, String> expectedHashes = {};
    int totalBytes = 0;
    int fileCount = 0;
    String? manifestHash;
    String? sourceUrl;
    if (await manifestFile.exists()) {
      try {
        final raw = await manifestFile.readAsString();
        if (raw.isNotEmpty) {
          final manifestJson = jsonDecode(raw);
          if (manifestJson is Map) {
            final manifest = UpdateManifest.fromJson(
              manifestJson.cast<String, dynamic>(),
            );
            manifest.files.forEach((path, info) {
              expectedHashes[path.replaceAll('\\', '/')] = info.sha256;
              totalBytes += info.size;
            });
            fileCount = manifest.files.length;
            manifestHash = computeStagedManifestHash(manifest);
            sourceUrl = manifest.downloadUrl;
          }
        }
      } catch (_) {
        // Defensive: corrupted manifest. Leave hashes empty — the caller
        // still learns about the staged version + time from the marker
        // fields populated below.
      }
    }

    return StagedUpdateInfo(
      stagedVersion: staged.version,
      stagedBuildNumber: staged.buildNumber,
      stagedAt: staged.stagedAt,
      fileCount: fileCount,
      totalBytes: totalBytes,
      expectedHashes: expectedHashes,
      manifestHash: manifestHash,
      sourceUrl: sourceUrl,
    );
  }

  /// Discard any staged update on disk. No-op when nothing is staged.
  Future<void> discardStaged() async {
    if (_activeOperation != null) {
      throw StateError(
        'Cannot discard a staged update while update $_activeOperation is in progress.',
      );
    }
    await _service.clearStagedUpdate();
    _staged = null;
    _stagedManifest = null;
    _updateStatus(
      const UpdateControllerStatus(
        state: UpdateLifecycleState.idle,
        message: 'Staged update discarded',
      ),
    );
  }

  /// Whether a manual rollback is currently possible. True only while a
  /// retained restore point exists on disk — i.e. an update was applied on
  /// this host and the next launch has not yet confirmed it healthy (the
  /// boot verifier reclaims the backup once it does). When false, the
  /// handler returns 501. Async because it probes the filesystem.
  Future<bool> rollbackSupported() => _service.hasRestorePoint();

  /// Roll back the last applied update by relaunching the external updater
  /// in `--rollback` mode (the same binary + backup machinery the
  /// auto-rollback path uses on failure). On success the host process
  /// restarts, so the returned future MAY never complete. Emits
  /// `UpdateApplyStarted` before the handoff. If the handoff returns, an
  /// `UpdateApplied` event follows; in production the process normally exits
  /// first and clients instead observe the disconnect/reconnect boundary.
  Future<void> rollback({required String jobId}) async {
    _beginOperation('rollback');
    try {
      if (!await _service.hasRestorePoint()) {
        throw UnsupportedError(
          'No restore point is available to roll back to. A rollback is only '
          'possible after an update is applied and before the next launch '
          'confirms it healthy.',
        );
      }
      // Rollback relaunches the updater and restarts the process, so it
      // uses the same host gate as apply. An unwired controller cannot
      // know whether a sequence is running.
      await _applySafetyCheck();

      _eventsController.add(
        UpdateApplyStartedEvent(jobId: jobId, version: 'rollback'),
      );
      _updateStatus(
        const UpdateControllerStatus(
          state: UpdateLifecycleState.installing,
          message: 'Rolling back to the previous version',
        ),
      );

      try {
        await _service.rollbackToPrevious();
        _eventsController.add(
          UpdateAppliedEvent(
            fromVersion: _currentVersion,
            toVersion: 'previous',
            restartRequired: true,
          ),
        );
      } catch (e) {
        _updateStatus(
          UpdateControllerStatus(
            state: UpdateLifecycleState.failed,
            lastError: e.toString(),
          ),
        );
        _eventsController.add(
          UpdateFailedEvent(
            jobId: jobId,
            phase: 'rollback',
            error: e.toString(),
          ),
        );
        rethrow;
      }
    } finally {
      _endOperation('rollback');
    }
  }

  /// Release any resources held by the controller (HTTP client, sockets).
  Future<void> dispose() async {
    await _eventsController.close();
    await _statusController.close();
    _service.dispose();
  }

  void _updateStatus(UpdateControllerStatus next) {
    _status = next;
    if (!_statusController.isClosed) _statusController.add(next);
  }

  void _beginOperation(String operation) {
    final active = _activeOperation;
    if (active != null) {
      throw StateError(
        'Cannot start update $operation while update $active is still in progress.',
      );
    }
    _activeOperation = operation;
  }

  void _endOperation(String operation) {
    if (_activeOperation == operation) _activeOperation = null;
  }

  void _settleCancellation() {
    if (_status.state != UpdateLifecycleState.canceling) return;
    final manifest = _lastManifest;
    _updateStatus(
      UpdateControllerStatus(
        state: _status.stagedVersion != null
            ? UpdateLifecycleState.staged
            : manifest != null
            ? UpdateLifecycleState.available
            : UpdateLifecycleState.idle,
        availableVersion: manifest?.version,
        availableBuildNumber: manifest?.buildNumber,
        requiresManualUpgrade: _lastOfferRequiresManualUpgrade,
        stagedVersion: _status.stagedVersion,
        stagedAt: _status.stagedAt,
        message: 'Canceled by operator',
      ),
    );
  }

  Future<DateTime?> _readTimestamp(String fileName) async {
    final file = File(p.join((await _stateDir()).path, fileName));
    if (!await file.exists()) return null;
    try {
      final raw = (await file.readAsString()).trim();
      if (raw.isEmpty) return null;
      return DateTime.tryParse(raw);
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _writeTimestamp(String fileName, DateTime ts) async {
    final file = File(p.join((await _stateDir()).path, fileName));
    await file.parent.create(recursive: true);
    await file.writeAsString(ts.toUtc().toIso8601String());
  }
}

/// The apply gate used when the host wires none.
///
/// Applying restarts the process, so a controller with no host gate cannot
/// know whether a sequence is running or the camera is exposing. It refuses
/// rather than assume the rig is idle; hosts pass their own check to allow
/// applies.
Future<void> _denyUnwiredUpdateApply() async {
  throw StateError(
    'Update apply refused: no host safety check is wired into this '
    'UpdateController, so imaging state cannot be verified.',
  );
}
