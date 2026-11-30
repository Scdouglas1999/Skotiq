import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

import '../harness/fixture.dart';

void main() {
  test(
    'every frame type a capture sends is a name the native capture knows',
    () {
      // The same file `every_frame_type_the_app_sends_asks_for_its_frame` in
      // frame_type.rs reads: each name is the native frame type of that name,
      // and the frame the camera is asked for.
      final pinned =
          fixture('wire_words/camera_frame_type_names.json')
              as Map<String, dynamic>;
      expect(
        FrameType.values.map((type) => type.name).toSet(),
        pinned.keys.toSet(),
      );
      for (final type in FrameType.values) {
        final taken = type == FrameType.snapshot ? 'Light' : type.imageType;
        expect(pinned[type.name], taken, reason: type.name);
      }
    },
  );
}
