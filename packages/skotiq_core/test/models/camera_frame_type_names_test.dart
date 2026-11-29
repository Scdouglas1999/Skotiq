import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

import '../harness/fixture.dart';

void main() {
  test(
    'every frame type a capture sends is a name the native capture knows',
    () {
      // The FFI capture takes `FrameType.name`. The same file
      // `every_name_the_app_sends_is_known` in frame_type.rs reads, so a frame
      // type added here without a native name fails one side or the other
      // instead of being taken as a light at night.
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
