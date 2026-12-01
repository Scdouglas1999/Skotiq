// Truth table for what a guider command surface may offer per guider state.
// Start (and Loop) only from an idle connected guider; every live,
// transitional or unknown state offers Stop and never Start.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  group('Phd2GuidingCapabilities', () {
    const idle = <Phd2State>[Phd2State.stopped, Phd2State.selected];
    const busyPhases = <Phd2State>[
      Phd2State.guiding,
      Phd2State.paused,
      Phd2State.calibrating,
      Phd2State.settling,
      Phd2State.looping,
      Phd2State.lostLock,
      Phd2State.unknown,
    ];

    test('Start is legal only from an idle guider', () {
      for (final s in idle) {
        expect(s.canStart, isTrue, reason: '$s must enable Start');
      }
      for (final s in busyPhases) {
        expect(s.canStart, isFalse, reason: '$s must NOT enable Start');
      }
    });

    test('Stop is legal from every live/transitional/uncertain state', () {
      for (final s in busyPhases) {
        expect(s.canStop, isTrue, reason: 'Stop must work from $s');
      }
      for (final s in idle) {
        expect(s.canStop, isFalse, reason: '$s has nothing to stop');
      }
    });

    test(
      'Stop works from Paused (there must be a truthful Stop affordance)',
      () {
        expect(Phd2State.paused.canStop, isTrue);
        expect(Phd2State.paused.canStart, isFalse);
      },
    );

    test('pause / resume are mutually exclusive and state-truthful', () {
      expect(Phd2State.guiding.canPause, isTrue);
      expect(Phd2State.guiding.canResume, isFalse);
      expect(Phd2State.paused.canResume, isTrue);
      expect(Phd2State.paused.canPause, isFalse);
      expect(Phd2State.calibrating.canPause, isFalse);
      expect(Phd2State.settling.canResume, isFalse);
    });

    test('dither only while actively guiding', () {
      expect(Phd2State.guiding.canDither, isTrue);
      for (final s in [
        ...idle,
        Phd2State.paused,
        Phd2State.settling,
        Phd2State.calibrating,
        Phd2State.looping,
        Phd2State.lostLock,
        Phd2State.unknown,
      ]) {
        expect(s.canDither, isFalse, reason: 'dither must be blocked in $s');
      }
    });

    test('loop only from an idle guider', () {
      for (final s in idle) {
        expect(s.canLoop, isTrue, reason: '$s must enable Loop');
      }
      for (final s in busyPhases) {
        expect(s.canLoop, isFalse, reason: 'loop must be blocked in $s');
      }
    });
  });
}
