// A linked client shows the host's frame under the identity the host gave it:
// the instant the host announced with the frame, which is the instant the host
// recorded when it saved the frame. A live-view region is anchored by that
// identity, so a host path never travels with the camera's own timestamp.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart';

void main() {
  final hostAt = DateTime.utc(2026, 11, 28, 4, 12, 9, 431);
  final cameraAt = DateTime.utc(2026, 11, 28, 4, 12, 14, 502);
  const live = '/host/data/scratch_frames/liveview_sim_camera_1.fits';

  test('the frame the host announced is shown by the host\'s instant', () {
    final shown = hostFrameIdentity(
      hint: HostFrameHint(
        width: 1920,
        height: 1080,
        filePath: live,
        capturedAt: hostAt,
      ),
      width: 1920,
      height: 1080,
      cameraTime: cameraAt,
    );
    expect(shown.capturedAt, hostAt);
    expect(shown.filePath, live);
  });

  test('a host path never travels with the camera\'s timestamp', () {
    final shown = hostFrameIdentity(
      hint: const HostFrameHint(width: 1920, height: 1080, filePath: live),
      width: 1920,
      height: 1080,
      cameraTime: cameraAt,
    );
    expect(shown.capturedAt, cameraAt);
    expect(shown.filePath, isNull);
  });

  test('a frame the host did not announce has no host path', () {
    final shown = hostFrameIdentity(
      hint: HostFrameHint(
        width: 4144,
        height: 2822,
        filePath: live,
        capturedAt: hostAt,
      ),
      width: 1920,
      height: 1080,
      cameraTime: cameraAt,
    );
    expect(shown.capturedAt, cameraAt);
    expect(shown.filePath, isNull);
  });

  test('the host record served with the pixels wins over an announcement', () {
    // Live view announced frame one; the pixels fetched are frame two on the
    // same path at the same size. The host's record for them names them.
    final secondAt = hostAt.add(const Duration(seconds: 5));
    final shown = hostFrameIdentity(
      hint: HostFrameHint(
        width: 1920,
        height: 1080,
        filePath: live,
        capturedAt: hostAt,
      ),
      record: (path: live, capturedAt: secondAt),
      width: 1920,
      height: 1080,
      cameraTime: cameraAt,
    );
    expect(shown.capturedAt, secondAt);
    expect(shown.filePath, live);
  });
}
