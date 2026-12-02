import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart' show LightFrameContext;
import 'package:skotiq_core/services.dart' show PredictiveAfConfig;
import 'package:skotiq_remote_protocol/wire_models.dart';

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
}
