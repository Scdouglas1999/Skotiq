// The live stacker says by kind why it left a frame out; the host answers by
// that kind, and the GUI and published bodies keep the text the refusal had
// before it had one.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

import '../harness/reply_fixture.dart';

void main() {
  const sentence = 'Alignment residual too high: 24.34px (max 10.00px)';

  test('each native live-stack refusal reads as its kind', () {
    final kinds = {
      bridge.ErrorKind.liveStackMisaligned: LiveStackRefusalKind.misaligned,
      bridge.ErrorKind.liveStackOtherFilter: LiveStackRefusalKind.otherFilter,
      bridge.ErrorKind.liveStackUnreadable: LiveStackRefusalKind.unreadable,
    };
    for (final MapEntry(key: native, value: kind) in kinds.entries) {
      final refusal = liveStackRefusalOf(
        bridge.SkotiqError(kind: native, message: sentence, retryable: false),
      );
      expect(refusal?.kind, kind);
      expect(refusal?.message, sentence);
    }
  });

  test('the text kept is the image error the refusal was before', () {
    expect(
      const LiveStackRefusal(
        LiveStackRefusalKind.misaligned,
        sentence,
      ).legacyText,
      'SkotiqError.imageError(field0: $sentence)',
    );
  });

  test('other failures carry no kind', () {
    expect(
      liveStackRefusalOf(
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.image,
          message: sentence,
          retryable: false,
        ),
      ),
      isNull,
    );
    expect(
      liveStackRefusalOf(
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.lightLeak,
          message: sentence,
          retryable: false,
        ),
      ),
      isNull,
    );
    expect(liveStackRefusalOf(Exception(sentence)), isNull);
    const counted = LiveStackRefusal(LiveStackRefusalKind.otherFilter, 'x');
    expect(
      liveStackRefusalOf(
        LiveStackingFrameRejected(
          reason: counted.legacyText,
          stats: LiveStackingStats(),
          refusal: counted,
        ),
      ),
      same(counted),
    );
  });

  test('a reference with too few stars reads with both counts the native '
      'refusal carries', () {
    final sample = replyFixtureObject('live_stack_too_few_reference_stars');
    final refusal = liveStackReferenceRefusalOf(
      bridge.SkotiqError(
        kind: bridge.ErrorKind.liveStackTooFewReferenceStars,
        message: sample['message'] as String,
        retryable: false,
      ),
    );
    expect(refusal?.detectedStars, sample['detectedStars']);
    expect(refusal?.requiredStars, sample['requiredStars']);
    expect(refusal?.message, sample['message']);
    expect(
      liveStackRefusalOf(
        bridge.SkotiqError(
          kind: bridge.ErrorKind.liveStackTooFewReferenceStars,
          message: sample['message'] as String,
          retryable: false,
        ),
      ),
      isNull,
    );
    expect(
      liveStackReferenceRefusalOf(
        bridge.SkotiqError(
          kind: bridge.ErrorKind.image,
          message: sample['message'] as String,
          retryable: false,
        ),
      ),
      isNull,
    );
  });
}
