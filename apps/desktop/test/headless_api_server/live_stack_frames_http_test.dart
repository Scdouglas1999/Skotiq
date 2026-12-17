// Stacking tonight's frames from a linked client, over a real socket: the
// host adds the frames behind the reference itself, and the client downloads
// the stacked pixels once for the reference instead of once per frame.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart' show ServerError;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_desktop/headless_api_server.dart';
import 'package:skotiq_remote_protocol/skotiq_remote_protocol.dart'
    show skotiqRelease;

import '../headless_api/handler_test_helpers.dart';

/// The host's stacker: every frame it is handed joins the stack.
class _HostStacker extends LocalLiveStackingService {
  _HostStacker(super.logger);

  final added = <String>[];
  Completer<void>? gate;
  bool _active = false;

  @override
  bool get isActive => _active;

  LiveStackingStats get _stats => LiveStackingStats(
    stackedFrameCount: added.length + 1,
    totalFramesAttempted: added.length + 1,
  );

  LiveStackingResult get _result => LiveStackingResult(
    width: 4,
    height: 2,
    data: Uint16List(8),
    stats: _stats,
    revision: added.length + 1,
  );

  @override
  Future<LiveStackingStats> start({
    String? referenceImagePath,
    LiveStackingConfig config = const LiveStackingConfig(),
    String? filterKey,
  }) async {
    _active = true;
    added.clear();
    return _stats;
  }

  @override
  Future<LiveStackingResult> addFrameFromFile(
    String imagePath, {
    String? filterKey,
  }) async {
    await gate?.future;
    added.add(imagePath);
    return _result;
  }

  @override
  Future<LiveStackingResult> getCurrentResult({
    String? filterKey,
    int? maxDimension,
  }) async =>
      _result;

  @override
  Future<LiveStackingStats> getStats({String? filterKey}) async => _stats;

  @override
  Future<void> stop({String? filterKey}) async => _active = false;
}

/// Counts the stacked-pixel downloads this client makes.
class _CountingClient extends http.BaseClient {
  final _inner = http.Client();
  int previewDownloads = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.url.path.endsWith('/preview')) {
      previewDownloads++;
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

void main() {
  late ProviderContainer host;
  late HeadlessApiServer server;
  late _CountingClient http;
  late NetworkBackend backend;
  late ProviderContainer client;
  late _HostStacker stacker;

  setUp(() async {
    host = createHeadlessTestContainer(
      overrides: [
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: skotiqRelease, buildNumber: 1),
        ),
        liveStackingServiceProvider.overrideWith(
          (ref) => stacker = _HostStacker(ref.read(loggingServiceProvider)),
        ),
      ],
    );
    server = HeadlessApiServer(
      port: 0,
      container: host,
      bindLocalOnly: true,
      authToken: 'admin-token',
    );
    await server.start();
    http = _CountingClient();
    backend = NetworkBackend(
      serverHost: '127.0.0.1',
      serverPort: server.actualPort,
      scheme: 'http',
      authToken: 'admin-token',
      autoConnectWebSocket: false,
      httpClient: http,
    );
    client = createHeadlessTestContainer(
      overrides: [
        loggingServiceProvider.overrideWithValue(LoggingService()),
        liveStackingServiceProvider.overrideWith(
          (ref) => LinkedLiveStackingService(
            ref.read(loggingServiceProvider),
            backend.remoteHost!.liveStack,
          ),
        ),
      ],
    );
  });

  tearDown(() async {
    client.dispose();
    backend.dispose();
    await server.stop();
    host.dispose();
  });

  test(
    "tonight's frames join the host stack without a download per frame",
    () async {
      const frames = [
        '/host/M31/Light_002.fits',
        '/host/M31/Light_003.fits',
        '/host/M31/Light_004.fits',
      ];

      await client
          .read(liveStackingProvider.notifier)
          .startFromFrames('/host/M31/Light_001.fits', frames);

      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (stacker.added.length < frames.length &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(stacker.added, frames);
      expect(
        host.read(liveStackingProvider).stats.stackedFrameCount,
        frames.length + 1,
      );
      expect(http.previewDownloads, 1);
      expect(
        client.read(liveStackingProvider).status,
        LiveStackingStatus.running,
      );

      // The host's runtime channel then describes the grown stack: the
      // client shows it after one more download.
      client
          .read(liveStackingProvider.notifier)
          .applyHostStack(
            LiveStackSummary.of(host.read(liveStackingProvider)),
            client.read(backendProvider),
          );
      final shown = DateTime.now().add(const Duration(seconds: 10));
      while (http.previewDownloads < 2 && DateTime.now().isBefore(shown)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        client.read(liveStackingProvider).stats.stackedFrameCount,
        frames.length + 1,
      );
      expect(http.previewDownloads, 2);
    },
  );

  test('a second batch waits for the first to be added', () async {
    await client
        .read(liveStackingProvider.notifier)
        .startFromFrames('/host/M31/Light_001.fits', const []);
    stacker.gate = Completer<void>();
    addTearDown(() {
      if (!stacker.gate!.isCompleted) stacker.gate!.complete();
    });

    await backend.remoteHost!.liveStack.stackingAddFrames([
      '/host/M31/Light_002.fits',
    ]);
    await expectLater(
      backend.remoteHost!.liveStack.stackingAddFrames([
        '/host/M31/Light_003.fits',
      ]),
      throwsA(
        isA<ServerError>().having(
          (e) => e.code,
          'code',
          'frames_already_adding',
        ),
      ),
    );
  });

  test(
    'a client is told when the host stops adding the earlier frames',
    () async {
      host.read(liveStackingServiceProvider);
      stacker.gate = Completer<void>();
      addTearDown(() {
        if (!stacker.gate!.isCompleted) stacker.gate!.complete();
      });
      await client.read(liveStackingProvider.notifier).startFromFrames(
        '/host/M31/Light_001.fits',
        const ['/host/M31/Light_002.fits', '/host/M31/Light_003.fits'],
      );
      final adding = server.jobManager
          .list(operation: JobOperation.liveStackAddFrames.wire)
          .single;
      server.jobManager.cancel(adding.jobId);
      stacker.gate!.complete();

      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (client.read(liveStackingProvider).errorMessage == null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        client.read(liveStackingProvider).errorMessage,
        'The host stopped adding the earlier frames.',
      );
      expect(
        client.read(liveStackingProvider).status,
        LiveStackingStatus.running,
      );
    },
  );

  test('frames for a stack with no reference are refused', () async {
    await expectLater(
      backend.remoteHost!.liveStack.stackingAddFrames([
        '/host/M31/Light_002.fits',
      ]),
      throwsA(
        isA<ServerError>().having((e) => e.code, 'code', 'no_active_stack'),
      ),
    );
  });
}
