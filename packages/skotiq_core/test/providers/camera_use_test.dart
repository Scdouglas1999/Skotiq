// What a linked client or a script is told is using the host's camera.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

void main() {
  ProviderContainer host({
    SequenceExecutionState run = SequenceExecutionState.idle,
    bool looping = false,
    bool apiExposure = false,
    bool capture = false,
  }) {
    final c = ProviderContainer(
      overrides: [
        manualLoopStatusProvider.overrideWith(
          (ref) => ManualLoopStatus(looping: looping),
        ),
        rawCameraExposureInFlightProvider.overrideWith((ref) => apiExposure),
        manualCaptureHoldsProvider.overrideWithValue(
          looping || apiExposure || capture,
        ),
      ],
    );
    addTearDown(c.dispose);
    c
        .read(runRecordProvider.notifier)
        .seed((record) => record.copyWith(lifecycle: run));
    return c;
  }

  test('nothing uses an idle camera', () {
    expect(cameraUseNow(host().read), isNull);
  });

  test('a Loop on the host is named as the Loop, between frames too', () {
    expect(cameraUseNow(host(looping: true).read), CameraUse.loop);
  });

  test('an exposure started over the API is named as one', () {
    expect(cameraUseNow(host(apiExposure: true).read), CameraUse.apiExposure);
  });

  test('a running sequence uses the camera; a paused one does not', () {
    expect(
      cameraUseNow(host(run: SequenceExecutionState.running).read),
      CameraUse.sequence,
    );
    expect(cameraUseNow(host(run: SequenceExecutionState.paused).read), isNull);
  });

  test('a snapshot on the host is a capture', () {
    expect(cameraUseNow(host(capture: true).read), CameraUse.capture);
  });
}
