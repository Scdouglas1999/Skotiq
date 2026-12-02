import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/backend/network_backend.dart';
import 'package:skotiq_core/src/backend/remote_host.dart';
import 'package:skotiq_remote_protocol/wire_models.dart';

import '../fakes/fakes.dart';

void main() {
  NetworkBackend backendWith(FakeNetworkClient client) {
    final backend = NetworkBackend(
      serverHost: '127.0.0.1',
      serverPort: 9999,
      webSocketPort: 9999,
      httpClient: client,
      autoConnectWebSocket: false,
    );
    addTearDown(backend.dispose);
    return backend;
  }

  test('the host\'s running catalog downloads leave out ended jobs', () async {
    final client = FakeNetworkClient()
      ..setResponse(
        '/api/jobs',
        method: 'GET',
        body:
            '{"jobs":['
            '{"jobId":"a","operation":"catalog.download","state":"running",'
            '"progress":0.5,"progressDetail":{"catalog":"dso"}},'
            '{"jobId":"b","operation":"catalog.download","state":"succeeded"},'
            '{"jobId":"c","operation":"catalog.download","state":"queued"}'
            '],"total":3}',
      );
    final catalogs = backendWith(client).remoteHost!.catalogs;

    final running = await catalogs.runningDownloads();

    expect(running.map((job) => job.jobId), ['a', 'c']);
    expect(HostCatalogs.downloadCatalogName(running.first), 'dso');
    expect(HostCatalogs.downloadCatalogName(running.last), isNull);
    final request = client.requestsFor('/api/jobs').single;
    expect(request.url.queryParameters, {
      'operation': JobOperation.catalogDownload.wire,
    });
  });
}
