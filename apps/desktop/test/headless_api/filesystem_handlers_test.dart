import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_desktop/headless_api/handlers/filesystem_handlers.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:shelf/shelf.dart';

import 'handler_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FileSystemHandlers', () {
    late ProviderContainer container;
    late FileSystemHandlers handlers;
    late Directory envBrowseRoot;

    setUp(() async {
      envBrowseRoot = await Directory.systemTemp.createTemp(
        'skotiq_browse_root_',
      );
      container = ProviderContainer(
        overrides: [appSettingsProvider.overrideWith(_TestSettings.new)],
      );
      handlers = FileSystemHandlers(
        container,
        environment: {
          'SKOTIQ_BROWSE_ROOTS': 'Capture Disk=${envBrowseRoot.path}',
        },
      );
    });

    tearDown(() async {
      container.dispose();
      if (await envBrowseRoot.exists()) {
        await envBrowseRoot.delete(recursive: true);
      }
    });

    test(
      'browse returns allow-listed roots with JSON helper headers',
      () async {
        final response = await translateHandlerErrors(
          handlers.handleBrowseDirectories(
            Request('GET', Uri.parse('http://localhost/api/files/browse')),
          ),
        );

        expect(response.statusCode, HttpStatus.ok);
        expect(response.headers['content-type'], 'application/json');
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['currentPath'], isNull);
        expect(body['directories'], isA<List>());
        final dirs = (body['directories'] as List).cast<Map>();
        expect(
          dirs,
          contains(
            allOf(
              containsPair('name', 'Capture Disk'),
              containsPair('path', envBrowseRoot.resolveSymbolicLinksSync()),
            ),
          ),
        );
      },
    );

    test('browse allows configured headless root children', () async {
      final child = await Directory(
        '${envBrowseRoot.path}${Platform.pathSeparator}session-001',
      ).create();

      final response = await translateHandlerErrors(
        handlers.handleBrowseDirectories(
          Request(
            'GET',
            Uri.parse(
              'http://localhost/api/files/browse?path=${Uri.encodeQueryComponent(envBrowseRoot.path)}',
            ),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.ok);
      final body = jsonDecode(await response.readAsString()) as Map;
      final dirs = (body['directories'] as List).cast<Map>();
      expect(
        dirs,
        contains(
          allOf(
            containsPair('name', 'session-001'),
            containsPair('path', child.resolveSymbolicLinksSync()),
          ),
        ),
      );
    });

    group('listing frame files for a host file picker', () {
      Future<Map> browse(String query) async {
        final response = await translateHandlerErrors(
          handlers.handleBrowseDirectories(
            Request(
              'GET',
              Uri.parse(
                'http://localhost/api/files/browse?path='
                '${Uri.encodeQueryComponent(envBrowseRoot.path)}$query',
              ),
            ),
          ),
        );
        expect(response.statusCode, HttpStatus.ok);
        return jsonDecode(await response.readAsString()) as Map;
      }

      setUp(() async {
        final root = envBrowseRoot.path;
        final sep = Platform.pathSeparator;
        await Directory('$root${sep}masters').create();
        await File('$root${sep}master_dark.fits').writeAsString('x');
        await File('$root${sep}Master_Flat.XISF').writeAsString('x');
        await File('$root${sep}notes.txt').writeAsString('x');
        final outside = await Directory.systemTemp.createTemp('skotiq_out_');
        addTearDown(() => outside.delete(recursive: true));
        final secret = await File(
          '${outside.path}${sep}secret.fits',
        ).writeAsString('x');
        await Link('$root${sep}linked.fits').create(secret.path);
      });

      test(
        'lists the frame files beside the folders, and nothing else',
        () async {
          final body = await browse('&files=frames');
          final real = envBrowseRoot.resolveSymbolicLinksSync();
          final sep = Platform.pathSeparator;
          final files = (body['files'] as List).cast<Map>();
          expect(files.map((file) => file['name']), [
            'master_dark.fits',
            'Master_Flat.XISF',
          ]);
          expect(files.first['path'], '$real${sep}master_dark.fits');
          expect(
            (body['directories'] as List).cast<Map>().map((d) => d['name']),
            ['masters'],
          );
        },
      );

      test('a folder browse lists no files', () async {
        final body = await browse('');
        expect(body['files'] ?? const [], isEmpty);
      });

      test('refuses a file kind it does not know', () async {
        final response = await translateHandlerErrors(
          handlers.handleBrowseDirectories(
            Request(
              'GET',
              Uri.parse(
                'http://localhost/api/files/browse?path='
                '${Uri.encodeQueryComponent(envBrowseRoot.path)}&files=txt',
              ),
            ),
          ),
        );
        expect(response.statusCode, HttpStatus.badRequest);
      });
    });

    test(
      'browse rejects existing directories outside configured roots',
      () async {
        final outside = await Directory.systemTemp.createTemp(
          'skotiq_outside_root_',
        );
        addTearDown(() async {
          if (await outside.exists()) {
            await outside.delete(recursive: true);
          }
        });

        final response = await translateHandlerErrors(
          handlers.handleBrowseDirectories(
            Request(
              'GET',
              Uri.parse(
                'http://localhost/api/files/browse?path=${Uri.encodeQueryComponent(outside.path)}',
              ),
            ),
          ),
        );

        expect(response.statusCode, HttpStatus.forbidden);
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['error'], 'path_not_allowed');
      },
    );

    test(
      'browse reports missing directory inside configured root as JSON not found',
      () async {
        final missingPath =
            '${envBrowseRoot.path}${Platform.pathSeparator}skotiq_missing_child';

        final response = await translateHandlerErrors(
          handlers.handleBrowseDirectories(
            Request(
              'GET',
              Uri.parse(
                'http://localhost/api/files/browse?path=${Uri.encodeQueryComponent(missingPath)}',
              ),
            ),
          ),
        );

        expect(response.statusCode, HttpStatus.notFound);
        expect(response.headers['content-type'], 'application/json');
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['error'], 'Directory not found');
      },
    );

    test(
      'browse rejects missing directories outside configured roots without leaking existence',
      () async {
        final missingOutside = Directory.systemTemp
            .createTempSync('skotiq_missing_outside_')
            .path;
        await Directory(missingOutside).delete(recursive: true);

        final response = await translateHandlerErrors(
          handlers.handleBrowseDirectories(
            Request(
              'GET',
              Uri.parse(
                'http://localhost/api/files/browse?path=${Uri.encodeQueryComponent(missingOutside)}',
              ),
            ),
          ),
        );

        expect(response.statusCode, HttpStatus.forbidden);
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['error'], 'path_not_allowed');
      },
    );

    test('validate directory reports required path errors as JSON', () async {
      final response = await translateHandlerErrors(
        handlers.handleValidateDirectory(
          Request(
            'POST',
            Uri.parse('http://localhost/api/files/validate'),
            body: jsonEncode({'path': ''}),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['valid'], isFalse);
      expect(body['error'], 'Path is required');
    });
  });
}

class _TestSettings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}
