part of '../network_backend.dart';

/// The plugins built into a linked imaging host, and turning them on or off.
class HostPlugins extends _HostDomain {
  HostPlugins(super.link);

  /// GET /api/plugins
  Future<List<RemotePluginManifest>> listPlugins() async {
    final response = await _get(PluginApi.listPlugins);
    return _rowsFromJson(response['items'], RemotePluginManifest.fromJson);
  }

  /// POST /api/plugins/{id}/enable
  Future<RemotePluginManifest> enablePlugin(String pluginId) async {
    final response = await _post(
      PluginApi.enablePlugin,
      path: {'pluginId': pluginId},
    );
    final manifest = response['manifest'];
    if (manifest is! Map) {
      throw StateError(
        'Malformed /plugins/enable response: missing manifest field',
      );
    }
    return RemotePluginManifest.fromJson(manifest.cast<String, dynamic>());
  }

  /// POST /api/plugins/{id}/disable
  Future<RemotePluginManifest> disablePlugin(String pluginId) async {
    final response = await _post(
      PluginApi.disablePlugin,
      path: {'pluginId': pluginId},
    );
    final manifest = response['manifest'];
    if (manifest is! Map) {
      throw StateError(
        'Malformed /plugins/disable response: missing manifest field',
      );
    }
    return RemotePluginManifest.fromJson(manifest.cast<String, dynamic>());
  }
}
