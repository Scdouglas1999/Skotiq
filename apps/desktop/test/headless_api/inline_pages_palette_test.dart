import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_desktop/headless_api/handlers/broadcast_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/static_file_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/system_handlers.dart';

/// `/pair` and `/broadcast` take their colors from the generated design
/// tokens (`web_common/tokens.css`), as the dashboard and run-watch do.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final declaredTokens = {
    for (final m in RegExp(
      r'--([\w-]+):',
    ).allMatches(File('web_common/tokens.css').readAsStringSync()))
      m.group(1)!,
  };

  Future<Response> pairPage() async {
    final tempDir = await Directory.systemTemp.createTemp('sk_pair_palette_');
    final logger = LoggingService(
      applicationSupportDirectoryProvider: () async => tempDir,
      currentLogFileProvider: () => null,
    );
    await logger.ensureInitialized();
    final container = ProviderContainer();
    addTearDown(() async {
      container.dispose();
      await logger.dispose();
      await tempDir.delete(recursive: true);
    });
    return SystemHandlers(
      container: container,
      logger: logger,
      staticFileHandlers: StaticFileHandlers(
        logger: logger,
        release: () => '9.6.0',
      ),
      view: SystemServerView(
        fingerprint: () => 'test',
        instanceId: () => 'test',
        currentEventSeq: () => 0,
        eventReplayBufferSize: () => 0,
        eventReplayBufferOldestSeq: () => null,
        port: () => 8080,
        bindLocalOnly: () => false,
        authRequired: () => true,
        availableAuthScopes: () => const ['control'],
        pairingModeWire: () => 'lan-open',
        tailscaleHost: () => null,
        relayApplianceId: () => null,
      ),
    ).handlePairPage(Request('GET', Uri.parse('http://localhost/pair')));
  }

  Future<Response> broadcastPage() {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    return BroadcastHandlers(container: container).handleBroadcastPage(
      Request('GET', Uri.parse('http://localhost/broadcast')),
    );
  }

  final pages = {'/pair': pairPage, '/broadcast': broadcastPage};

  for (final MapEntry(key: path, value: load) in pages.entries) {
    test(
      '$path loads the tokens before its own style, and its CSP lets it',
      () async {
        final response = await load();
        final html = await response.readAsString();
        final tokens = html.indexOf(
          '<link rel="stylesheet" href="/dashboard/css/tokens.css">',
        );
        expect(tokens, isNonNegative);
        expect(html.indexOf('<style>'), greaterThan(tokens));
        expect(
          response.headers['content-security-policy'],
          contains("style-src 'self' 'unsafe-inline'"),
        );
      },
    );

    test('$path colors read the tokens', () async {
      final html = await (await load()).readAsString();
      final values = RegExp(
        r'--(?:color|tint)-[\w-]+:\s*([^;]+);',
      ).allMatches(html).map((m) => m.group(1)!.trim()).toList();
      expect(values, isNotEmpty);
      for (final value in values) {
        final token = RegExp(
          r'^(?:var\(--([\w-]+)\)|rgba\(var\(--([\w-]+)\), [\d.]+\))$',
        ).firstMatch(value);
        expect(token, isNotNull, reason: '$value is not a token');
        final name = token!.group(1) ?? token.group(2)!;
        expect(declaredTokens, contains(name), reason: '--$name');
      }
      final style = html.substring(
        html.indexOf('<style>'),
        html.indexOf('</style>'),
      );
      expect(
        RegExp(
          r'#[0-9A-Fa-f]{3,8}\b|rgba\(\d',
        ).allMatches(style).map((m) => m.group(0)),
        everyElement('#000'),
        reason: 'only the image stage is a literal black',
      );
    });
  }
}
