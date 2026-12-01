part of '../sequencer_handlers.dart';

/// What the sequencer routes keep between requests. It lives as long as the
/// container, so a server rebuilt on the same process (a changed port or
/// remote-access switch) keeps a loaded run's summary and assignments.
final _hostSequencerStateProvider = Provider<_HostSequencerState>((ref) {
  final state = _HostSequencerState();
  ref.onDispose(state.forgetLoadedWirePlan);
  return state;
});

class _HostSequencerState {
  /// Device ids a caller assigned on purpose through
  /// `POST /api/sequencer/devices`, keyed by type. `null` records an explicit
  /// clear, which is why absence and `null` are kept distinct.
  ///
  /// Only that endpoint writes here, never the start-time wiring: the map
  /// holds instructions ("use this camera"), not what happened to be
  /// connected last time, so a camera since unplugged does not survive as a
  /// phantom assignment.
  final Map<DeviceType, String?> explicitlyAssignedDeviceIds = {};

  /// Metadata from the most recent `POST /api/sequencer/load`, used to open
  /// the `imaging_sessions` row for a headless run. Null before the first
  /// load.
  _WireSequenceSummary? lastLoadedWire;

  /// The plan a remote client last wrote into the editor, serialized, so a
  /// later client write can tell whether it replaces edits made on this host.
  String? lastPeerEditorFingerprint;

  /// The app's reading of the plan `POST /api/sequencer/load` loaded, as it
  /// sits in the editor, serialized. While the editor holds that plan a start
  /// runs the tree the caller loaded, not the app's reading of it; any other
  /// plan in the editor (an edit, another plan opened) forgets it.
  String? loadedWirePlanFingerprint;
  ProviderSubscription<Sequence?>? loadedWirePlanWatch;

  void forgetLoadedWirePlan() {
    loadedWirePlanWatch?.close();
    loadedWirePlanWatch = null;
    loadedWirePlanFingerprint = null;
  }
}
