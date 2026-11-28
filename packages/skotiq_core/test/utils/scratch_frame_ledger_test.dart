// The imaging host's record of which frame each scratch file holds, by its
// own instant for the frame, and which camera capture that frame was. The
// last-image endpoint names the capture it serves by this record, so a client
// gets the host's identity with the pixels rather than from an announcement
// that may be about another frame.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/utils.dart';

void main() {
  const cam = 'sim_camera_1';
  const live = '/host/data/scratch_frames/liveview_sim_camera_1.fits';
  final firstAt = DateTime.utc(2026, 11, 28, 4, 12, 9, 431);
  final secondAt = DateTime.utc(2026, 11, 28, 4, 12, 14, 440);
  const firstCapture = '2026-11-28T04:12:14.502Z';
  const secondCapture = '2026-11-28T04:12:19.511Z';

  test('a saved capture is named by the host path and instant', () {
    final ledger = ScratchFrameLedger()..noteCapture(cam, firstCapture);
    ledger.beginWrite(live);
    ledger.saved(cam, live, firstAt);
    expect(ledger.frameAt(live), firstAt);
    expect(ledger.frameOfCapture(cam, firstCapture), (
      path: live,
      capturedAt: firstAt,
    ));
  });

  test('a capture not saved yet has no host name', () {
    final ledger = ScratchFrameLedger()..noteCapture(cam, firstCapture);
    ledger
      ..beginWrite(live)
      ..saved(cam, live, firstAt)
      ..noteCapture(cam, secondCapture);
    expect(ledger.frameOfCapture(cam, secondCapture), isNull);
  });

  test('while the file is written it names no frame', () {
    final ledger = ScratchFrameLedger()..noteCapture(cam, firstCapture);
    ledger
      ..beginWrite(live)
      ..saved(cam, live, firstAt)
      ..noteCapture(cam, secondCapture)
      ..beginWrite(live);
    expect(ledger.frameAt(live), isNull);
    expect(ledger.frameOfCapture(cam, firstCapture), isNull);
    expect(ledger.frameOfCapture(cam, secondCapture), isNull);
    ledger.saved(cam, live, secondAt);
    expect(ledger.frameOfCapture(cam, secondCapture), (
      path: live,
      capturedAt: secondAt,
    ));
  });

  test('a write under another extension clears the same frame', () {
    final ledger = ScratchFrameLedger()..noteCapture(cam, firstCapture);
    ledger
      ..beginWrite(live)
      ..saved(cam, live, firstAt)
      ..beginWrite(live.replaceFirst('.fits', '.xisf'));
    expect(ledger.frameAt(live), isNull);
    expect(ledger.frameOfCapture(cam, firstCapture), isNull);
  });
}
