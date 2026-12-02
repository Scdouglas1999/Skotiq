part of '../network_backend.dart';

/// The runtime state a linked imaging host mirrors to its clients, and what a client reports back.
class HostRuntimeMirror extends _HostDomain {
  HostRuntimeMirror(super.link);

  /// Drops the link's cached device discovery, so the next read asks the host.
  void invalidateDeviceCache() => _link.invalidateDeviceCache();

  Future<CapturedImageResult?> cameraGetLastImage(
    String deviceId, {
    int? maxWidth,
  }) => _link.cameraGetLastImage(deviceId, maxWidth: maxWidth);

  /// The host's latest value of every runtime channel.
  Future<List<HostRuntimeUpdate>> getHostRuntimeState() async {
    final response = await _get(RuntimeStateApi.getState);
    final raw = response['updates'];
    if (raw is! List) {
      throw const FormatException('runtime/state has no updates list');
    }
    final updates = <HostRuntimeUpdate>[];
    for (final item in raw.whereType<Map>()) {
      final update = HostRuntimeUpdate.fromJson(
        Map<String, dynamic>.from(item),
      );
      if (update != null) updates.add(update);
    }
    return updates;
  }

  /// Send a value this client computed for [channel] to the host.
  Future<void> reportRuntimeState({
    required String channel,
    required Map<String, dynamic>? value,
    required String origin,
  }) async {
    await _post(
      RuntimeStateApi.report,
      body: RuntimeReportRequest(
        channel: channel,
        origin: origin,
        value: value,
      ).toJson(),
      maxAttempts: 1,
    );
  }
}
