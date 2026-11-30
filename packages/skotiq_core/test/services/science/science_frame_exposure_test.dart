import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/services/frame_header.dart';
import 'package:skotiq_core/src/services/science/science_processing_service.dart';

void main() {
  test('a frame without a capture row takes its exposure from EXPTIME, '
      'else EXPOSURE', () {
    double? exposure(Map<String, Object> cards) =>
        ScienceProcessingService.frameExposureSeconds(null, FrameHeader(cards));
    expect(exposure({'EXPTIME': 60, 'EXPOSURE': 30}), 60);
    expect(exposure({'EXPOSURE': 120}), 120);
    expect(exposure({}), isNull);
    expect(ScienceProcessingService.frameExposureSeconds(null, null), isNull);
  });
}
