/// Every route of the remote API, in the order the host matches them.
library;

import 'dart:convert';

import 'api_route.dart';
import 'api_route_index.dart';
import 'routes/analytics_api.dart';
import 'routes/atlas_api.dart';
import 'routes/auth_api.dart';
import 'routes/auxiliary_api.dart';
import 'routes/backup_api.dart';
import 'routes/broadcast_api.dart';
import 'routes/calibration_api.dart';
import 'routes/calibration_library_api.dart';
import 'routes/catalog_api.dart';
import 'routes/co_imaging_api.dart';
import 'routes/collaboration_api.dart';
import 'routes/darkroom_delivery_api.dart';
import 'routes/db_read_api.dart';
import 'routes/depth_lock_api.dart';
import 'routes/device_api.dart';
import 'routes/device_discovery_api.dart';
import 'routes/dome_api.dart';
import 'routes/equipment_api.dart';
import 'routes/file_system_api.dart';
import 'routes/first_light_api.dart';
import 'routes/flat_wizard_api.dart';
import 'routes/forensics_api.dart';
import 'routes/focus_model_api.dart';
import 'routes/framing_api.dart';
import 'routes/guiding_api.dart';
import 'routes/imaging_api.dart';
import 'routes/job_api.dart';
import 'routes/log_api.dart';
import 'routes/mosaic_api.dart';
import 'routes/narrator_api.dart';
import 'routes/pairing_api.dart';
import 'routes/planetarium_api.dart';
import 'routes/planning_data_api.dart';
import 'routes/plugin_api.dart';
import 'routes/post_session_api.dart';
import 'routes/profile_api.dart';
import 'routes/push_api.dart';
import 'routes/replay_debug_api.dart';
import 'routes/run_watch_api.dart';
import 'routes/runtime_state_api.dart';
import 'routes/safety_monitor_api.dart';
import 'routes/scheduler_api.dart';
import 'routes/science_api.dart';
import 'routes/sequence_management_api.dart';
import 'routes/sequencer_api.dart';
import 'routes/session_api.dart';
import 'routes/session_ownership_api.dart';
import 'routes/stacking_api.dart';
import 'routes/static_file_api.dart';
import 'routes/suggestion_api.dart';
import 'routes/sync_api.dart';
import 'routes/system_api.dart';
import 'routes/target_api.dart';
import 'routes/transient_api.dart';
import 'routes/update_api.dart';
import 'routes/weather_api.dart';
import 'routes/web_rtc_live_view_api.dart';
import 'routes/web_socket_api.dart';

/// The API areas in match order, each with the name the browser pages use
/// for it (`js/routes.js`, [apiRoutesJavaScript]). A request goes to the first
/// route, in this order and then in each area's declaration order, whose
/// method and path match, so a literal path must come before a parameter that
/// would also accept it.
const List<(String, List<ApiEndpoint>)> apiRouteAreas = [
  ('SystemApi', SystemApi.values),
  ('PairingApi', PairingApi.values),
  ('PushApi', PushApi.values),
  ('AuthApi', AuthApi.values),
  ('CollaborationApi', CollaborationApi.values),
  ('DeviceDiscoveryApi', DeviceDiscoveryApi.values),
  ('DeviceApi', DeviceApi.values),
  ('GuidingApi', GuidingApi.values),
  ('ImagingApi', ImagingApi.values),
  ('SequencerApi', SequencerApi.values),
  ('ReplayDebugApi', ReplayDebugApi.values),
  ('ForensicsApi', ForensicsApi.values),
  ('EquipmentApi', EquipmentApi.values),
  ('ProfileApi', ProfileApi.values),
  ('SessionApi', SessionApi.values),
  ('TargetApi', TargetApi.values),
  ('SequenceManagementApi', SequenceManagementApi.values),
  ('FlatWizardApi', FlatWizardApi.values),
  ('MosaicApi', MosaicApi.values),
  ('CoImagingApi', CoImagingApi.values),
  ('AnalyticsApi', AnalyticsApi.values),
  ('WeatherApi', WeatherApi.values),
  ('FileSystemApi', FileSystemApi.values),
  ('ScienceApi', ScienceApi.values),
  ('SuggestionApi', SuggestionApi.values),
  ('TransientApi', TransientApi.values),
  ('FirstLightApi', FirstLightApi.values),
  ('AtlasApi', AtlasApi.values),
  ('BackupApi', BackupApi.values),
  ('SyncApi', SyncApi.values),
  ('RuntimeStateApi', RuntimeStateApi.values),
  ('FramingApi', FramingApi.values),
  ('PlanetariumApi', PlanetariumApi.values),
  ('DomeApi', DomeApi.values),
  ('NarratorApi', NarratorApi.values),
  ('SafetyMonitorApi', SafetyMonitorApi.values),
  ('AuxiliaryApi', AuxiliaryApi.values),
  ('SchedulerApi', SchedulerApi.values),
  ('PlanningDataApi', PlanningDataApi.values),
  ('FocusModelApi', FocusModelApi.values),
  ('StackingApi', StackingApi.values),
  ('PostSessionApi', PostSessionApi.values),
  ('DarkroomDeliveryApi', DarkroomDeliveryApi.values),
  ('DepthLockApi', DepthLockApi.values),
  ('JobApi', JobApi.values),
  ('SessionOwnershipApi', SessionOwnershipApi.values),
  ('UpdateApi', UpdateApi.values),
  ('RunWatchApi', RunWatchApi.values),
  ('BroadcastApi', BroadcastApi.values),
  ('LogApi', LogApi.values),
  ('CalibrationApi', CalibrationApi.values),
  ('CalibrationLibraryApi', CalibrationLibraryApi.values),
  ('CatalogApi', CatalogApi.values),
  ('DbReadApi', DbReadApi.values),
  ('PluginApi', PluginApi.values),
  ('WebRtcLiveViewApi', WebRtcLiveViewApi.values),
  ('StaticFileApi', StaticFileApi.values),
  ('WebSocketApi', WebSocketApi.values),
];

/// [apiRouteAreas] without their names.
final List<List<ApiEndpoint>> apiRouteGroups = List.unmodifiable([
  for (final (_, group) in apiRouteAreas) group,
]);

final List<ApiEndpoint> apiEndpoints = List.unmodifiable([
  for (final group in apiRouteGroups) ...group,
]);

/// The index over [apiEndpoints], for asking which route a method and path
/// belong to.
final ApiRouteIndex apiRouteIndex = ApiRouteIndex([
  for (final endpoint in apiEndpoints) endpoint.route,
]);

/// The `METHOD /path` list `GET /api/info` advertises: the API routes and
/// the WebSocket upgrades, without the browser pages.
///
/// Sorted by path, then method. [apiEndpoints] is in match order, which
/// changes whenever a route moves between groups; a client that diffs or
/// caches this list should not see that.
final List<String> advertisedApiEndpoints = () {
  final routes =
      [
        for (final endpoint in apiEndpoints)
          if (endpoint.route.method == ApiMethod.ws ||
              endpoint.route.path.startsWith('/api/'))
            endpoint.route,
      ]..sort((a, b) {
        final byPath = a.path.compareTo(b.path);
        return byPath != 0 ? byPath : a.signature.compareTo(b.signature);
      });
  return List<String>.unmodifiable([
    for (final route in routes) route.signature,
  ]);
}();

/// The paths served without a token, sorted. A page root (`/dashboard`)
/// stands for everything under it.
final List<String> publicApiPaths = () {
  final paths = {
    for (final endpoint in apiEndpoints)
      if (endpoint.route.scope == ApiScope.public) endpoint.route.path,
  };
  return List<String>.unmodifiable(
    paths
        .where(
          (path) => !paths.any(
            (root) => root != '/' && path != root && path.startsWith('$root/'),
          ),
        )
        .toList()
      ..sort(),
  );
}();

/// Every route as a browser script: `SKOTIQ_ROUTES['<Area>.<name>']` is
/// `[method, path]`, the path template with `<name>` parameters. The host
/// serves it as `js/routes.js`; the pages name routes by key and never write
/// a path.
String apiRoutesJavaScript() {
  final entries = [
    for (final (area, group) in apiRouteAreas)
      for (final endpoint in group)
        '  ${jsonEncode('$area.${(endpoint as Enum).name}')}: '
            '[${jsonEncode(endpoint.route.method.wireName)}, '
            '${jsonEncode(endpoint.route.path)}],',
  ].join('\n');
  return "'use strict';\n\n"
      '// The routes of the remote API, served by the host from apiRouteAreas\n'
      '// (skotiq_remote_protocol). Do not copy them.\n'
      'const SKOTIQ_ROUTES = Object.freeze({\n$entries\n});\n';
}
