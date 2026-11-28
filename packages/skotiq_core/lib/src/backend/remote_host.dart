import 'network_backend.dart';
import 'network_backend/host_data/remote_depthlock_anchor.dart';
import 'network_backend/host_data/remote_host_calibration_library.dart';
import 'network_backend/host_data/remote_notes_journal.dart';
import 'network_backend/host_data/remote_observation_log.dart';
import 'network_backend/host_data/remote_observing_lists_store.dart';
import 'network_backend/host_data/remote_polar_alignment_log.dart';
import 'demo_backend/demo_backend.dart';
import 'disconnected_backend.dart';
import 'ffi_backend.dart';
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
        HostHistory,
        HostImagingRecords,
        HostLiveStack,
        HostLogs,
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
  RemoteHost._(this._backend);

  /// The host of a client that is not linked to one. Every role it hands out
  /// refuses with [HostNotLinkedException] and opens no connection, so a
  /// client never shows its own database as the imaging host's.
  /// [dispose] releases it.
  factory RemoteHost.unlinked() => RemoteHost._(NetworkBackend.unlinked());

  /// Releases a host made by [RemoteHost.unlinked]. A linked host is released
  /// with its backend.
  void dispose() => _backend.dispose();

  final NetworkBackend _backend;

  static final _hosts = Expando<RemoteHost>('RemoteHost');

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

  HostCalibrationTools get calibrationTools => _backend;

  HostImagingRecords get imagingRecords => _backend;

  HostDeviceControl get devices => _backend;

  HostFiles get files => _backend;

  HostFlatWizard get flatWizard => _backend;

  HostFocusModels get focusModels => _backend;

  HostProfiles get profiles => _backend;

  HostBackups get backups => _backend;

  HostCatalogs get catalogs => _backend;

  HostCloudSync get cloudSync => _backend;

  HostLogs get logs => _backend;

  HostNotifications get notifications => _backend;

  HostPlugins get plugins => _backend;

  HostUpdates get updates => _backend;

  HostScience get science => _backend;

  HostTransients get transients => _backend;

  HostSkyAtlas get skyAtlas => _backend;

  HostControlSession get control => _backend;

  HostNightControl get night => _backend;

  HostLiveStack get liveStack => _backend;

  HostPlanningData get planning => _backend;

  HostPostSession get postSession => _backend;

  HostSequenceLibrary get sequences => _backend;

  HostRuntimeMirror get runtimeMirror => _backend;

  HostSecondaryRig get secondaryRig => _backend;

  HostPointing get pointing => _backend;

  HostRigSettings get rigSettings => _backend;

  HostHistory get history => _backend;

  HostNotes get notes => _backend;

  HostRunState get runState => _backend;

  HostCalibrationFrames get calibrationFrames => _backend;

  HostReplayDebug get replayDebug => _backend;

  HostWeather get weather => _backend;

  /// Everything the host announces: device and run events and the
  /// notifications that its stored data changed.
  Stream<SkotiqEvent> get events => _backend.eventStream;

  /// The host's saved targets, sequences, sessions and runs, as the row types
  /// the local database yields (`TargetLibrary`, `SequenceLibrary`,
  /// `SessionHistory`, `RunHistory`).
  late final RemoteHostRecords records = (() {
    final role = RemoteHostRecords(_backend);
    return _trackDisposable(role, role.dispose);
  })();

  /// A new instance per call: the caller keeps it for as long as it wants
  /// that [pollInterval] and disposes it. The host does not register a
  /// callback, so a rebuilt provider does not leave the previous poll attached
  /// until this backend itself is disposed.
  RemoteScienceProducts scienceProducts({
    Duration pollInterval = HostPoll.defaultInterval,
  }) => RemoteScienceProducts(_backend, pollInterval: pollInterval);

  late final SettingRows scienceSettingRows = RemoteScienceSettingRows(
    _backend,
  );

  late final PhotometricTransforms photometricTransforms =
      RemotePhotometricTransforms(science);

  late final DepthLockAnchor depthLockAnchor = RemoteDepthLockAnchor(_backend);
}

extension HostDataDispatch on SkotiqBackend {
  /// The remote side of the host-data roles, or null when host data lives in
  /// this process's own database (a local backend, or no host at all).
  ///
  /// One [RemoteHost] per backend instance, so the roles it hands out are
  /// stable for as long as that backend is current and can be compared by
  /// identity.
  RemoteHost? get remoteHost => _remoteHostOf(this);

  /// Where this backend's imaging host is. See [HostPlace].
  HostPlace get hostPlace => _placeOf(this);

  /// True when the device drivers are loaded in this process, so device calls
  /// that have no backend method yet may go straight to the bridge.
  bool get ownsDeviceBridge => this is FfiBackend;
}

/// The same questions for a backend held as its sequencer role, which is how
/// the shell and the run screens receive it.
extension SequencerRoleHostDispatch on SequencerBackend {
  RemoteHost? get remoteHost => _remoteHostOf(this);

  HostPlace get hostPlace => _placeOf(this);
}

RemoteHost? _remoteHostOf(Object backend) {
  if (backend is! NetworkBackend) return null;
  return RemoteHost._hosts[backend] ??= RemoteHost._(backend);
}

HostPlace _placeOf(Object backend) => switch (backend) {
  NetworkBackend() => HostPlace.linked,
  DisconnectedBackend() => HostPlace.none,
  DemoBackend() => HostPlace.demo,
  _ => HostPlace.rigHere,
};

/// The same questions for a backend held as its diagnostics role, which is
/// how the notification router and the host sync binding receive it.
extension DiagnosticsRoleHostDispatch on DiagnosticsBackend {
  RemoteHost? get remoteHost => _remoteHostOf(this);

  HostPlace get hostPlace => _placeOf(this);

  bool get ownsDeviceBridge => this is FfiBackend;
}

/// The same question for a backend held as its device role, which is how the
/// device state notifiers receive it.
extension DeviceRoleHostDispatch on DeviceBackend {
  RemoteHost? get remoteHost => _remoteHostOf(this);

  HostPlace get hostPlace => _placeOf(this);
}

extension HostLinkIdentity on HostLink {
  /// Names this host among the hosts this client has linked to: address,
  /// port, scheme and pinned certificate. Used to key per-host preferences.
  String get identity =>
      '${scheme.toLowerCase()}://'
      '${serverHost.trim().toLowerCase()}:$serverPort|'
      '${pinnedFingerprint?.trim().toLowerCase() ?? ''}';
}
