import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_remote_protocol/wire.dart' show kDefaultHeadlessPort;

// A linked host for tests: a mock of the link whose host hands out one mock
// per domain. Script a domain on `backend.host.<domain>`; script the link and
// the backend roles on the backend itself.

class MockHostBackups extends Mock implements HostBackups {}

class MockHostCalibrationFrames extends Mock implements HostCalibrationFrames {}

class MockHostCalibrationTools extends Mock implements HostCalibrationTools {}

class MockHostCatalogs extends Mock implements HostCatalogs {}

class MockHostCloudSync extends Mock implements HostCloudSync {}

class MockHostControlSession extends Mock implements HostControlSession {}

class MockHostDeviceControl extends Mock implements HostDeviceControl {}

class MockHostFiles extends Mock implements HostFiles {}

class MockHostFlatWizard extends Mock implements HostFlatWizard {}

class MockHostFocusModels extends Mock implements HostFocusModels {}

class MockHostForensics extends Mock implements HostForensics {}

class MockHostHistory extends Mock implements HostHistory {}

class MockHostImagingRecords extends Mock implements HostImagingRecords {}

class MockHostLiveStack extends Mock implements HostLiveStack {}

class MockHostLogs extends Mock implements HostLogs {}

class MockHostMosaics extends Mock implements HostMosaics {}

class MockHostNightControl extends Mock implements HostNightControl {}

class MockHostNotes extends Mock implements HostNotes {}

class MockHostNotifications extends Mock implements HostNotifications {}

class MockHostPlanningData extends Mock implements HostPlanningData {}

class MockHostPlugins extends Mock implements HostPlugins {}

class MockHostPointing extends Mock implements HostPointing {}

class MockHostPostSession extends Mock implements HostPostSession {}

class MockHostProfiles extends Mock implements HostProfiles {}

class MockHostReplayDebug extends Mock implements HostReplayDebug {}

class MockHostRigSettings extends Mock implements HostRigSettings {}

class MockHostRunState extends Mock implements HostRunState {}

class MockHostRuntimeMirror extends Mock implements HostRuntimeMirror {}

class MockHostScience extends Mock implements HostScience {}

class MockHostSecondaryRig extends Mock implements HostSecondaryRig {}

class MockHostSequenceLibrary extends Mock implements HostSequenceLibrary {}

class MockHostSkyAtlas extends Mock implements HostSkyAtlas {}

class MockHostStackAndShare extends Mock implements HostStackAndShare {}

class MockHostTransients extends Mock implements HostTransients {}

class MockHostUpdates extends Mock implements HostUpdates {}

class MockHostWeather extends Mock implements HostWeather {}

/// One mock per domain of a linked host, as `RemoteHost` names them.
class HostDomainMocks {
  final backups = MockHostBackups();
  final calibrationFrames = MockHostCalibrationFrames();
  final calibrationTools = MockHostCalibrationTools();
  final catalogs = MockHostCatalogs();
  final cloudSync = MockHostCloudSync();
  final control = MockHostControlSession();
  final devices = MockHostDeviceControl();
  final files = MockHostFiles();
  final flatWizard = MockHostFlatWizard();
  final focusModels = MockHostFocusModels();
  final forensics = MockHostForensics();
  final history = MockHostHistory();
  final imagingRecords = MockHostImagingRecords();
  final liveStack = MockHostLiveStack();
  final logs = MockHostLogs();
  final mosaics = MockHostMosaics();
  final night = MockHostNightControl();
  final notes = MockHostNotes();
  final notifications = MockHostNotifications();
  final planning = MockHostPlanningData();
  final plugins = MockHostPlugins();
  final pointing = MockHostPointing();
  final postSession = MockHostPostSession();
  final profiles = MockHostProfiles();
  final replayDebug = MockHostReplayDebug();
  final rigSettings = MockHostRigSettings();
  final runState = MockHostRunState();
  final runtimeMirror = MockHostRuntimeMirror();
  final science = MockHostScience();
  final secondaryRig = MockHostSecondaryRig();
  final sequences = MockHostSequenceLibrary();
  final skyAtlas = MockHostSkyAtlas();
  final stackAndShare = MockHostStackAndShare();
  final transients = MockHostTransients();
  final updates = MockHostUpdates();
  final weather = MockHostWeather();

  List<Object> get all => [
    backups,
    calibrationFrames,
    calibrationTools,
    catalogs,
    cloudSync,
    control,
    devices,
    files,
    flatWizard,
    focusModels,
    forensics,
    history,
    imagingRecords,
    liveStack,
    logs,
    mosaics,
    night,
    notes,
    notifications,
    planning,
    plugins,
    pointing,
    postSession,
    profiles,
    replayDebug,
    rigSettings,
    runState,
    runtimeMirror,
    science,
    secondaryRig,
    sequences,
    skyAtlas,
    stackAndShare,
    transients,
    updates,
    weather,
  ];
}

/// A mock of a linked host's [NetworkBackend] whose `remoteHost` hands out
/// [host]'s domain mocks.
///
/// The link names a host (`http://linked-host.test` on the default port), so
/// `HostLink.identity` resolves; a test stubs these again to name another.
/// A domain member that the real domain answers through the backend (the
/// profile list, the sequencer status, a job wait, ...) answers through this
/// mock's own stub until the test scripts the domain's.
class MockLinkedBackend extends Mock implements NetworkBackend {
  MockLinkedBackend() {
    _registerFallbacks();
    when(() => scheme).thenReturn('http');
    when(() => serverHost).thenReturn('linked-host.test');
    when(() => serverPort).thenReturn(kDefaultHeadlessPort);
    _answerThroughBackend();
    RemoteHost.attach(this, domains: host.all);
  }

  final host = HostDomainMocks();

  void _answerThroughBackend() {
    when(
      () => host.control.sequencerGetStatus(),
    ).thenAnswer((_) => sequencerGetStatus());
    when(() => host.imagingRecords.getImageThumbnail(any())).thenAnswer(
      (call) => getImageThumbnail(call.positionalArguments[0] as int),
    );
    when(() => host.imagingRecords.getSessionImageRows(any())).thenAnswer(
      (call) => getSessionImageRows(call.positionalArguments[0] as int),
    );
    when(
      () => host.pointing.cancelJob(any()),
    ).thenAnswer((call) => cancelJob(call.positionalArguments[0] as String));
    for (final wait in [
      host.pointing.awaitJobCompletion,
      host.postSession.awaitJobCompletion,
    ]) {
      when(
        () => wait(
          any(),
          timeout: any(named: 'timeout'),
          pollInterval: any(named: 'pollInterval'),
        ),
      ).thenAnswer(
        (call) => awaitJobCompletion(
          call.positionalArguments[0] as String,
          timeout: call.namedArguments[#timeout] as Duration,
          pollInterval: call.namedArguments[#pollInterval] as Duration,
        ),
      );
    }
    when(
      () => host.stackAndShare.followJob(
        any(),
        timeout: any(named: 'timeout'),
        pollInterval: any(named: 'pollInterval'),
        onUpdate: any(named: 'onUpdate'),
      ),
    ).thenAnswer(
      (call) => followJob(
        call.positionalArguments[0] as String,
        timeout: call.namedArguments[#timeout] as Duration,
        pollInterval: call.namedArguments[#pollInterval] as Duration,
        onUpdate: call.namedArguments[#onUpdate] as void Function(RemoteJob)?,
      ),
    );
    when(() => host.profiles.getProfiles()).thenAnswer((_) => getProfiles());
    when(
      () => host.profiles.getActiveProfile(),
    ).thenAnswer((_) => getActiveProfile());
    when(() => host.profiles.saveProfile(any())).thenAnswer(
      (call) => saveProfile(call.positionalArguments[0] as EquipmentProfile),
    );
    when(
      () =>
          host.profiles.saveProfileFields(any(), fields: any(named: 'fields')),
    ).thenAnswer(
      (call) => saveProfileFields(
        call.positionalArguments[0] as EquipmentProfile,
        fields: call.namedArguments[#fields] as Set<String>?,
      ),
    );
    when(() => host.profiles.deleteProfile(any())).thenAnswer(
      (call) => deleteProfile(call.positionalArguments[0] as String),
    );
    when(
      () => host.profiles.loadProfile(any()),
    ).thenAnswer((call) => loadProfile(call.positionalArguments[0] as String));
    when(
      () => host.runtimeMirror.cameraGetLastImage(
        any(),
        maxWidth: any(named: 'maxWidth'),
      ),
    ).thenAnswer(
      (call) => cameraGetLastImage(
        call.positionalArguments[0] as String,
        maxWidth: call.namedArguments[#maxWidth] as int?,
      ),
    );
    when(
      () => host.runtimeMirror.invalidateDeviceCache(),
    ).thenAnswer((_) => invalidateDeviceCache());
    when(
      () => host.weather.getSafetyStatus(deviceId: any(named: 'deviceId')),
    ).thenAnswer(
      (call) =>
          getSafetyStatus(deviceId: call.namedArguments[#deviceId] as String?),
    );
    when(
      () => host.calibrationTools.eventStream,
    ).thenAnswer((_) => eventStream);
    when(
      () => host.notifications.pushNotificationStream,
    ).thenAnswer((_) => pushNotificationStream);
  }
}

void _registerFallbacks() {
  registerFallbackValue(Duration.zero);
  registerFallbackValue(
    const EquipmentProfile(id: 'fallback', name: 'fallback'),
  );
}
