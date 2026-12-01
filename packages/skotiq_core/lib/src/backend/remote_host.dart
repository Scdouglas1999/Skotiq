import 'package:meta/meta.dart';

import 'network_backend.dart';
import 'network_backend/host_data/remote_depthlock_anchor.dart';
import 'network_backend/host_data/remote_host_calibration_library.dart';
import 'network_backend/host_data/remote_notes_journal.dart';
import 'network_backend/host_data/remote_observation_log.dart';
import 'network_backend/host_data/remote_observing_lists_store.dart';
import 'network_backend/host_data/remote_polar_alignment_log.dart';
import 'demo_backend/demo_backend.dart';
import 'disconnected_backend.dart';
import 'host_place.dart';
import 'roles/host_data/calibration_library.dart';
import 'roles/host_data/depthlock_anchor.dart';
import 'roles/host_data/host_link.dart';
import 'roles/host_data/notes_journal.dart';
import '../database/stores/observation_log.dart';
import '../database/stores/observing_lists_store.dart';
import '../database/stores/polar_alignment_log.dart';
import 'skotiq_backend.dart';
import 'network_backend/host_data/host_poll.dart';
import 'network_backend/host_data/remote_host_records.dart';
import 'network_backend/host_data/remote_science_products.dart';
import '../database/stores/science_products.dart';
import 'roles/host_data/photometric_transforms.dart';
import 'network_backend/host_data/remote_photometric_transforms.dart';
import '../models/backend/backend_types.dart';

export 'host_place.dart';
export 'roles/host_data/host_link.dart';
// The host-only roles a RemoteHost hands out.
export 'network_backend.dart'
    show
        HostBackups,
        HostCalibrationFrames,
        HostCalibrationTools,
        HostCatalogs,
        HostCloudSync,
        HostControlSession,
        HostDeviceControl,
        HostFiles,
        HostFlatWizard,
        HostFocusModels,
        HostForensics,
        HostHistory,
        HostImagingRecords,
        HostLiveStack,
        HostLogs,
        HostMosaics,
        HostNightControl,
        HostNotes,
        HostNotifications,
        HostPlanningData,
        HostPointing,
        HostPostSession,
        HostProfiles,
        HostReplayDebug,
        HostRigSettings,
        HostRunState,
        HostRuntimeMirror,
        HostScience,
        HostSecondaryRig,
        HostSequenceLibrary,
        HostSettingsRows,
        HostSkyAtlas,
        HostStackAndShare,
        HostTransients,
        HostUpdates,
        HostWeather,
        RemoteScienceBundle;

/// The host's side of everything a linked client reaches over the link.
///
/// Data both sides keep (observing lists, the calibration library, sessions,
/// ...) is one role interface with a local implementation, a DAO or service in
/// this process, and a remote one built here. Its provider is a
/// `hostRoleProvider` (`providers/host_role.dart`), which picks the side:
///
/// ```dart
/// final observingListsStoreProvider = hostRoleProvider<ObservingListsStore>(
///   here: (ref) => ref.watch(observingListsDaoProvider),
///   linked: (ref, host) => host.observingLists,
/// );
/// ```
///
/// What only a linked host has (its backups, logs, updates, weather verdict,
/// ...) is a class over the link (`network_backend/host_*.dart`), read through
/// a `linkedOnlyProvider` half (`providers/linked_host.dart`).
final class RemoteHost {
  RemoteHost._(this._backend, [this._standIns = const []]);

  /// The host of a client that is not linked to one. Every role it hands out
  /// refuses with [HostNotLinkedException] and opens no connection, so a
  /// client never shows its own database as the imaging host's.
  /// [dispose] releases it.
  factory RemoteHost.unlinked() => RemoteHost._(NetworkBackend.unlinked());

  /// Releases a host made by [RemoteHost.unlinked]. A linked host is released
  /// with its backend.
  void dispose() => _backend.dispose();

  /// Makes [backend]'s host one whose domains are [domains] where one of a
  /// domain's type is given, and built over [backend]'s link otherwise. For a
  /// test that scripts what a linked host answers; call it before anything
  /// reads `backend.remoteHost`.
  @visibleForTesting
  static void attach(
    NetworkBackend backend, {
    required Iterable<Object> domains,
  }) => _hosts[backend] = RemoteHost._(backend, List.unmodifiable(domains));

  final NetworkBackend _backend;
  final List<Object> _standIns;

  static final _hosts = Expando<RemoteHost>('RemoteHost');

  Domain _domain<Domain>(Domain Function(NetworkBackend link) build) {
    final standIns = _standIns.whereType<Domain>();
    return standIns.isEmpty ? build(_backend) : standIns.first;
  }

  T _trackDisposable<T>(T role, void Function() dispose) {
    _backend.registerOnDispose(dispose);
    return role;
  }

  late final CalibrationLibrary calibrationLibrary =
      RemoteHostCalibrationLibrary(_backend);

  late final ObservationLog observationLog = (() {
    final role = RemoteObservationLog(_backend);
    return _trackDisposable(role, role.dispose);
  })();

  late final NotesJournal notesJournal = (() {
    final role = RemoteNotesJournal(notes);
    return _trackDisposable(role, role.dispose);
  })();

  late final PolarAlignmentLog polarAlignmentLog = (() {
    final role = RemotePolarAlignmentLog(history);
    return _trackDisposable(role, role.dispose);
  })();

  late final ObservingListsStore observingLists = (() {
    final role = RemoteObservingListsStore(_backend);
    return _trackDisposable(role, role.dispose);
  })();

  /// The connection to the host: where it is and whether it answers.
  HostLink get link => _backend;

  late final HostCalibrationTools calibrationTools = _domain(
    HostCalibrationTools.new,
  );

  late final HostImagingRecords imagingRecords = _domain(
    HostImagingRecords.new,
  );

  late final HostDeviceControl devices = _domain(HostDeviceControl.new);

  late final HostFiles files = _domain(HostFiles.new);

  late final HostFlatWizard flatWizard = _domain(HostFlatWizard.new);

  late final HostFocusModels focusModels = _domain(HostFocusModels.new);

  late final HostProfiles profiles = _domain(HostProfiles.new);

  late final HostBackups backups = _domain(HostBackups.new);

  late final HostCatalogs catalogs = _domain(HostCatalogs.new);

  late final HostCloudSync cloudSync = _domain(HostCloudSync.new);

  late final HostLogs logs = _domain(HostLogs.new);

  late final HostNotifications notifications = _domain(HostNotifications.new);

  late final HostPlugins plugins = _domain(HostPlugins.new);

  late final HostUpdates updates = _domain(HostUpdates.new);

  late final HostScience science = _domain(HostScience.new);

  late final HostTransients transients = _domain(HostTransients.new);

  late final HostForensics forensics = _domain(HostForensics.new);

  late final HostSkyAtlas skyAtlas = _domain(HostSkyAtlas.new);

  late final HostControlSession control = _domain(HostControlSession.new);

  late final HostNightControl night = _domain(HostNightControl.new);

  late final HostLiveStack liveStack = _domain(HostLiveStack.new);

  late final HostMosaics mosaics = _domain(HostMosaics.new);

  late final HostStackAndShare stackAndShare = _domain(HostStackAndShare.new);

  late final HostPlanningData planning = _domain(HostPlanningData.new);

  late final HostPostSession postSession = _domain(HostPostSession.new);

  late final HostSequenceLibrary sequences = _domain(HostSequenceLibrary.new);

  late final HostRuntimeMirror runtimeMirror = _domain(HostRuntimeMirror.new);

  late final HostSecondaryRig secondaryRig = _domain(HostSecondaryRig.new);

  late final HostPointing pointing = _domain(HostPointing.new);

  late final HostRigSettings rigSettings = _domain(HostRigSettings.new);

  late final HostHistory history = _domain(HostHistory.new);

  late final HostNotes notes = _domain(HostNotes.new);

  late final HostRunState runState = _domain(HostRunState.new);

  late final HostCalibrationFrames calibrationFrames = _domain(
    HostCalibrationFrames.new,
  );

  late final HostReplayDebug replayDebug = _domain(HostReplayDebug.new);

  late final HostWeather weather = _domain(HostWeather.new);

  /// Everything the host announces: device and run events and the
  /// notifications that its stored data changed.
  Stream<SkotiqEvent> get events => _backend.eventStream;

  /// The host's saved targets, sequences, sessions and runs, as the row types
  /// the local database yields (`TargetLibrary`, `SequenceLibrary`,
  /// `SessionHistory`, `RunHistory`).
  late final RemoteHostRecords records = (() {
    final role = RemoteHostRecords(
      _backend,
      records: imagingRecords,
      sequences: sequences,
    );
    return _trackDisposable(role, role.dispose);
  })();

  /// A new instance per call: the caller keeps it for as long as it wants
  /// that [pollInterval] and disposes it. The host does not register a
  /// callback, so a rebuilt provider does not leave the previous poll attached
  /// until this backend itself is disposed.
  RemoteScienceProducts scienceProducts({
    Duration pollInterval = HostPoll.defaultInterval,
  }) => RemoteScienceProducts(
    _backend,
    science: science,
    history: history,
    pollInterval: pollInterval,
  );

  late final SettingRows scienceSettingRows = RemoteScienceSettingRows(
    rigSettings,
  );

  late final PhotometricTransforms photometricTransforms =
      RemotePhotometricTransforms(science);

  late final DepthLockAnchor depthLockAnchor = RemoteDepthLockAnchor(_backend);
}

extension HostDataDispatch on BackendRole {
  /// The remote side of the host-data roles, or null when host data lives in
  /// this process's own database (a local backend, or no host at all).
  ///
  /// One [RemoteHost] per backend instance, so the roles it hands out are
  /// stable for as long as that backend is current and can be compared by
  /// identity.
  RemoteHost? get remoteHost {
    final backend = this;
    if (backend is! NetworkBackend) return null;
    return RemoteHost._hosts[backend] ??= RemoteHost._(backend);
  }

  /// Where this backend's imaging host is. See [HostPlace] and
  /// [PlacedBackend].
  HostPlace get hostPlace => switch (this) {
    PlacedBackend(:final place) => place,
    NetworkBackend() => HostPlace.linked,
    DisconnectedBackend() => HostPlace.none,
    DemoBackend() => HostPlace.demo,
    _ => HostPlace.rigHere,
  };
}

extension HostLinkIdentity on HostLink {
  /// Names this host among the hosts this client has linked to: address,
  /// port, scheme and pinned certificate. Used to key per-host preferences.
  String get identity =>
      '${scheme.toLowerCase()}://'
      '${serverHost.trim().toLowerCase()}:$serverPort|'
      '${pinnedFingerprint?.trim().toLowerCase() ?? ''}';
}
