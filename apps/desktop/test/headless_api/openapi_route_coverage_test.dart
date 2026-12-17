import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_desktop/headless_api/openapi.dart';
import 'package:skotiq_remote_protocol/wire.dart';

void main() {
  group('OpenAPI spec', () {
    test('OpenAPI spec lists every advertised HTTP route', () {
      final routes = [
        for (final endpoint in apiEndpoints)
          if (endpoint.route.path.startsWith('/api/')) endpoint.route,
      ];
      final spec = buildOpenApiSpec(routes: routes, port: 8080);
      final paths = spec['paths'] as Map<String, dynamic>;

      for (final route in routes.where((r) => r.method != ApiMethod.ws)) {
        expect(
          paths[openApiPath(route.path)],
          contains(route.method.wireName.toLowerCase()),
          reason: 'OpenAPI must include advertised route $route.',
        );
      }

      expect(
        paths.keys.any((path) => path == '/events'),
        isFalse,
        reason:
            'WebSocket endpoints are advertised in /api/info but not OpenAPI.',
      );
    });

    // Field test 2026-12-16: the document gave no request fields, so the
    // tester could not find the query that bounds last-image or the body of
    // clear-calibration.
    Map<String, dynamic> operation(ApiEndpoint endpoint) {
      final spec = buildOpenApiSpec(routes: [endpoint.route], port: 8080);
      final paths = spec['paths'] as Map<String, dynamic>;
      return (paths[openApiPath(endpoint.route.path)]
              as Map<String, dynamic>)[endpoint.route.method.wireName
              .toLowerCase()]
          as Map<String, dynamic>;
    }

    test('a route that declares its query fields lists them', () {
      final parameters =
          (operation(DeviceApi.cameraGetLastImageJpeg)['parameters'] as List)
              .cast<Map<String, dynamic>>();
      expect(parameters.map((p) => p['name']), [
        'deviceId',
        'maxWidth',
        'quality',
      ]);
      expect(parameters.first['required'], isTrue);
      expect(parameters.first['in'], 'query');
      expect((parameters[1]['schema'] as Map)['type'], 'integer');
    });

    test('a route that declares its body fields lists them', () {
      final body =
          operation(GuidingApi.phd2ClearCalibration)['requestBody']
              as Map<String, dynamic>;
      final schema =
          ((body['content'] as Map)['application/json'] as Map)['schema']
              as Map;
      expect((schema['properties'] as Map)['which'], {
        'type': 'string',
        'description':
            'Default both. PHD2 calibrates again at the next '
            'POST /api/guider/start-guiding.',
        'enum': ['mount', 'ao', 'both'],
      });
      expect(body['required'], isFalse);

      final expose =
          operation(DeviceApi.cameraExpose)['requestBody']
              as Map<String, dynamic>;
      final exposeSchema =
          ((expose['content'] as Map)['application/json'] as Map)['schema']
              as Map;
      expect(exposeSchema['required'], ['deviceId', 'exposureTime']);
      expect(expose['required'], isTrue);
    });
  });
}
