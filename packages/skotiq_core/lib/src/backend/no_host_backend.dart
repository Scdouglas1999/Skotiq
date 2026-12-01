import 'dart:typed_data';

import 'roles/host_local_backend.dart';
import 'skotiq_backend.dart';
import '../models/backend/backend_types.dart';

/// A backend with no imaging host behind it: the backend of a client that is
/// not linked, and the phone's demo rig for everything it does not simulate.
///
/// Every operation it does not answer fails through its future with
/// [refusal]. The operations all return futures, so they are answered in one
/// place by [noSuchMethod]; the members that are not futures are spelled out
/// here, and `disconnected_backend_contract_test.dart` fails when a new
/// non-future member is added to a role without an answer.
mixin NoHostBackend implements SkotiqBackend, HostLocalBackend {
  /// The error an operation named [member] fails with.
  Object refusal(String member);

  @override
  bool get dispatchPluginNodesLocally => true;

  @override
  Set<DeviceType> get nativeReconnectedDeviceTypes => const {};

  // No host, no run: a lost or returned device has nothing to pause or resume.
  @override
  Future<DeviceLossOutcome> sequencerDeviceLost(String deviceType) async =>
      (checkpointError: null, pauseError: null);

  @override
  Future<bool> sequencerDeviceBack(String deviceType) async => false;

  @override
  Uint8List autoStretchImage({
    required int width,
    required int height,
    required List<int> data,
  }) {
    throw refusal('stretching stacked images');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<Never>.error(
    refusal(_memberName(invocation.memberName)),
    StackTrace.current,
  );

  static String _memberName(Symbol symbol) {
    final text = symbol.toString();
    final match = RegExp(r'Symbol\("([^"]*)"\)').firstMatch(text);
    return match?.group(1) ?? text;
  }
}
