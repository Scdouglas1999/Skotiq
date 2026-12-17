// Saving the live stack from a linked client, over a real socket: the host
// writes the FITS master into its own folder and master library, and the
// client copies the file to the destination its operator picked.

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart' show ServerError;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_desktop/headless_api_server.dart';
import 'package:skotiq_remote_protocol/skotiq_remote_protocol.dart'
    show skotiqRelease;

import '../headless_api/handler_test_helpers.dart';

const _stats = LiveStackingStats(
  stackedFrameCount: 32,
  totalFramesAttempted: 33,
  rejectedAlignmentFailures: 1,
  avgMatchedPairs: 40,
  avgAlignmentResidual: 0.4,
  totalSigmaRejectedPixels: 1000,
  totalIntegrationSecs: 3840,
);

/// The host's stacker: with 32 frames in it when [active], and refusing
/// every query before its first frame like the native stacker otherwise.
class _HostStacker extends LocalLiveStackingService {
  _HostStacker(super.logger, {required this.active});

  final bool active;

  @override
  bool get isActive => active;

  @override
  Future<LiveStackingStats> getStats({String? filterKey}) async {
    if (!active) throw StateError('Live stacker not initialized');
    return _stats;
  }

  @override
  Future<LiveStackingResult> getCurrentResult({
    String? filterKey,
    int? maxDimension,
  }) async =>
      const LiveStackingResult(width: 4, height: 2, data: [], stats: _stats);
}

void main() {
  late Directory temp;
  late ProviderContainer host;
  late HeadlessApiServer server;
  late NetworkBackend client;
  var stackerActive = true;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('stack_master_http_');
    host = createHeadlessTestContainer(
      overrides: [
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: skotiqRelease, buildNumber: 1),
        ),
        liveStackingServiceProvider.overrideWith(
          (ref) => _HostStacker(
            ref.read(loggingServiceProvider),
            active: stackerActive,
          ),
        ),
        liveStackMastersDirProvider.overrideWith(
          (ref) async => '${temp.path}/host_masters',
        ),
        liveStackMasterLibraryProvider.overrideWith((ref) {
          final stacker = ref.watch(liveStackingServiceProvider);
          return LiveStackMasterLibrary(
            currentResult: stacker.getCurrentResult,
            saveMaster: (path) async {
              File(path).writeAsBytesSync([83, 73, 77, 80, 76, 69]);
              return LiveStackingMasterSave(
                filePath: path,
                stackedFrameCount: 32,
                format: LiveStackingMasterFormat.fitsMaster,
                totalIntegrationSecs: 3840,
              );
            },
            writePreview: (_, __) async {},
            masters: ref.watch(integratedMastersDaoProvider),
            readHeader: (_) async => FrameHeader(const {'OBJECT': 'M 31'}),
          );
        }),
      ],
    );
    server = HeadlessApiServer(
      port: 0,
      container: host,
      bindLocalOnly: true,
      authToken: 'admin-token',
    );
    await server.start();
    client = NetworkBackend(
      serverHost: '127.0.0.1',
      serverPort: server.actualPort,
      scheme: 'http',
      authToken: 'admin-token',
      autoConnectWebSocket: false,
    );
  });

  tearDown(() async {
    client.dispose();
    await server.stop();
    host.dispose();
    temp.deleteSync(recursive: true);
    stackerActive = true;
  });

  test('the host files the master and the client gets its copy', () async {
    final saver = LinkedLiveStackMasterSaver(
      host: client.remoteHost!.liveStack,
      render: LiveStackMasterLibrary(
        currentResult: () => throw StateError('no render on this path'),
        saveMaster: (_) => throw StateError('no render on this path'),
        writePreview: (_, __) async {},
        masters: host.read(integratedMastersDaoProvider),
      ),
    );
    final destination = '${temp.path}/client/M31.fits';

    final saved = await saver.save(destination);

    expect(saved.saved.filePath, destination);
    expect(saved.saved.stackedFrameCount, 32);
    expect(saved.saved.totalIntegrationSecs, 3840);
    expect(File(destination).readAsBytesSync(), [83, 73, 77, 80, 76, 69]);

    final row = (await host.read(integratedMastersDaoProvider).getAll()).single;
    expect(saved.masterId, row.id);
    expect(row.name, 'M 31 live stack');
    expect(row.masterFitsPath, startsWith('${temp.path}/host_masters/'));
    expect(row.masterFitsPath, endsWith('.fits'));
  });

  test(
    'a host with nothing stacked refuses the save as an empty stack',
    () async {
      stackerActive = false;

      await expectLater(
        client.remoteHost!.liveStack.stackingSaveMaster(),
        throwsA(
          isA<ServerError>()
              .having((e) => e.httpStatus, 'status', 409)
              .having((e) => e.code, 'code', 'stack_empty'),
        ),
      );
    },
  );

  test('a master the host does not have is not served', () async {
    await expectLater(
      client.remoteHost!.liveStack.stackingDownloadMaster(
        404,
        '${temp.path}/x.fits',
      ),
      throwsA(isA<ServerError>().having((e) => e.httpStatus, 'status', 404)),
    );
  });
}
