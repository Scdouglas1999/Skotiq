import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart'
    show
        CalibrationMasterRecord,
        CalibrationMasterRetractRequest,
        CalibrationMasterType,
        LightFrameContext;
import 'package:skotiq_core/services.dart' show PredictiveAfConfig;
import 'package:skotiq_core/src/backend/network_backend.dart';
import 'package:skotiq_core/src/backend/network_backend/host_data/remote_imaging_records.dart';
import 'package:skotiq_core/src/backend/remote_host.dart';
import 'package:skotiq_remote_protocol/wire.dart';

import '../fakes/fakes.dart';

/// A linked client whose requests [client] records.
RemoteHost _hostOver(FakeNetworkClient client) {
  final backend = NetworkBackend(
    serverHost: '127.0.0.1',
    serverPort: 9999,
    webSocketPort: 9999,
    httpClient: client,
    autoConnectWebSocket: false,
  );
  addTearDown(backend.dispose);
  return backend.remoteHost!;
}

Map<String, dynamic> _sentBody(FakeNetworkClient client, String path) =>
    jsonDecode(client.requestsFor(path).single.body!) as Map<String, dynamic>;

void main() {
  test('the light context a client sends is the body the host match reads', () {
    const context = LightFrameContext(
      cameraId: 'cam-1',
      gain: 120,
      offset: 30,
      exposureSeconds: 300,
      temperature: -10,
      filter: 'Ha',
      binX: 2,
      binY: 2,
      opticalTrainId: 'train-a',
      sensorWidth: 4144,
      sensorHeight: 2822,
      readoutMode: 'High Gain',
    );
    final body = CalibrationLibraryMatchRequest.fromBody(
      RequestBody(context.toJson()),
    );
    expect(body.toJson(), context.toJson());
  });

  test(
    'the predictive-focus config a client sends is the body the host reads',
    () {
      const config = PredictiveAfConfig();
      final body = PredictiveAfConfigUpdate.fromBody(
        RequestBody(config.toJson()),
      );
      expect(body.toJson(), config.toJson());
    },
  );

  test('the profile order a client sends is the body the host reads', () async {
    final client = FakeNetworkClient()
      ..setResponse(ProfileApi.reorderProfiles.route.path, method: 'POST');

    await _hostOver(client).profiles.reorderProfilesRemote([3, 1, 2]);

    final sent = _sentBody(client, ProfileApi.reorderProfiles.route.path);
    expect(sent, {
      'profileIds': [3, 1, 2],
    });
    expect(ProfileReorderRequest.fromBody(RequestBody(sent)).toJson(), sent);
  });

  test('the session a client creates is the body the host reads', () async {
    final client = FakeNetworkClient()
      ..setResponse(
        AnalyticsApi.createSession.route.path,
        method: 'POST',
        body: '{"status":"created","id":9}',
      );
    final records = RemoteImagingRecords(_hostOver(client).imagingRecords);
    addTearDown(records.dispose);

    final id = await records.startSession(name: 'M31', targetId: 4);

    expect(id, 9);
    final sent = _sentBody(client, AnalyticsApi.createSession.route.path);
    expect(sent, {'name': 'M31', 'targetId': 4});
    expect(SessionCreateRequest.fromBody(RequestBody(sent)).toJson(), sent);
  });

  test('the master a client retracts is the body the host reads', () async {
    final client = FakeNetworkClient()
      ..setResponse(CalibrationLibraryApi.retract.route.path, method: 'POST');

    await _hostOver(client).calibrationLibrary.retractPublishedMaster(
      CalibrationMasterRecord(
        type: CalibrationMasterType.flat,
        id: 12,
        filePath: null,
        isMaster: true,
        createdAt: DateTime.utc(2026, 12, 1),
      ),
    );

    final sent = _sentBody(client, CalibrationLibraryApi.retract.route.path);
    expect(sent, {'type': 'flat', 'id': 12});
    expect(
      CalibrationMasterRetractRequest.fromBody(RequestBody(sent)).toJson(),
      sent,
    );
  });

  test('the run start a client sends is the body the host reads', () async {
    final client = FakeNetworkClient()
      ..setResponse(SequencerApi.start.route.path, method: 'POST');

    await _hostOver(client).runState.sequencerStartOnHost(
      handoffDecisions: {7: 'resume'},
      ignoreUnavailableHistory: true,
    );

    final sent = _sentBody(client, SequencerApi.start.route.path);
    expect(sent, {
      'handoffDecisions': {'7': 'resume'},
      'ignoreUnavailableHistory': true,
    });
    expect(
      SequencerStartRequest.fromBody(
        RequestBody(sent),
        decisions: const {'resume'},
      ).toJson(),
      sent,
    );
  });
}
