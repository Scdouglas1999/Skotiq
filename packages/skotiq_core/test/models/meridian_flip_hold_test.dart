import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  test('the hold before the flip runs under both meridian-timed methods', () {
    const settings = MeridianFlipSettings(
      pauseBeforeMeridianMinutes: 10,
      minutesPastMeridian: 5,
      hourAngleThreshold: 0.25,
    );

    expect(settings.holdMinutesBeforeFlip, 15);
    expect(
      settings
          .copyWith(triggerMethod: MeridianTriggerMethod.hourAngleThreshold)
          .holdMinutesBeforeFlip,
      25,
    );
    for (final method in [
      MeridianTriggerMethod.minutesBeforeLimit,
      MeridianTriggerMethod.onTrackingLimitHit,
    ]) {
      expect(
        settings.copyWith(triggerMethod: method).holdMinutesBeforeFlip,
        isNull,
        reason: '$method',
      );
    }
    expect(
      settings
          .copyWith(
            triggerMethod: MeridianTriggerMethod.hourAngleThreshold,
            pauseBeforeMeridianMinutes: 0,
          )
          .holdMinutesBeforeFlip,
      isNull,
    );
  });
}
