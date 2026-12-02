// A run's stored error text can carry the cancellation notice. Only that exact
// notice is a stop; a genuine fault whose text merely contains the word
// "canceled" stays an error. The counter-inputs below are strings the stack
// really emits.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show SequencerStop, SequencerTriggerAction;
import 'package:skotiq_core/src/models/sequence/run_stop_classification.dart';

void main() {
  group('isStoredRunStopNotice', () {
    test('every stop notice an older run row can carry', () {
      for (final notice in const [
        'Sequence canceled',
        'Sequence canceled',
        'Stopped by user',
        'stopped by the user',
        'Stopped by operator',
        'Stopped by the operator',
        ' Stopped by request ',
      ]) {
        expect(isStoredRunStopNotice(notice), isTrue, reason: notice);
      }
    });

    test('a fault that mentions a stop is still a fault', () {
      expect(isStoredRunStopNotice('Stopped by request: mount fault'), isFalse);
      expect(isStoredRunStopNotice('Slew canceled by the mount'), isFalse);
    });
  });

  group('isSequenceCanceledNotice', () {
    test('recognizes the notice, in either spelling', () {
      expect(isSequenceCanceledNotice(kSequenceCanceledNotice), isTrue);
      expect(isSequenceCanceledNotice('Sequence canceled'), isTrue);
      expect(isSequenceCanceledNotice('Sequence canceled'), isTrue);
      expect(isSequenceCanceledNotice('  sequence CANCELED  '), isTrue);
    });

    // A substring test on "canceled" swallows every one of these, so a night
    // with a real fault reports no errors at all.
    test('a real fault whose text contains "canceled" is NOT a stop', () {
      const realFaults = <String>[
        // native/.../instructions/temperature_compensation.rs
        'Temperature compensation canceled',
        // native/.../executor/preflight.rs documents this mid-run failure
        'Canceled: Target',
        'focuser move was canceled by the driver',
        'slew canceled by the mount (limit switch)',
        'Autofocus canceled: star lost',
        'Sequence canceled by the dome roof interlock',
      ];
      for (final fault in realFaults) {
        expect(
          isSequenceCanceledNotice(fault),
          isFalse,
          reason: 'a fault must survive: $fault',
        );
      }
    });

    test('an unrelated failure is not a stop', () {
      expect(isSequenceCanceledNotice('Camera disconnected'), isFalse);
      expect(isSequenceCanceledNotice(''), isFalse);
    });
  });

  // WHO ended the run. Every stop sends the same cancellation, so only the
  // stop rows can name a cause.
  group('sequenceStopDecisionOf', () {
    test('a parking trigger is authorship, named by its trigger', () {
      final decision = sequenceStopDecisionOf(
        const SequencerStop.trigger(
          triggerId: 'dawn_approaching',
          triggerName: 'Dawn Approaching',
        ),
      );

      expect(decision, isNotNull);
      expect(decision!.author, SequenceStopAuthor.system);
      expect(decision.origin, 'dawn_approaching');
      expect(decision.parked, isTrue);
      expect(
        sequenceStopCauseClause(decision),
        'by the Dawn Approaching trigger',
      );
      expect(
        sequenceStoppedMessage(decision),
        'Parked by the Dawn Approaching trigger',
      );
    });

    test('a trigger with neither id nor name names nobody', () {
      expect(
        sequenceStopDecisionOf(
          const SequencerStop.trigger(triggerId: ' ', triggerName: ''),
        ),
        isNull,
      );
    });

    test('the operator, the autopilot and a subsystem are told apart', () {
      expect(
        sequenceStopDecisionOf(const SequencerStop.operator_())?.author,
        SequenceStopAuthor.operatorPress,
      );
      expect(
        sequenceStopDecisionOf(const SequencerStop.autopilot())?.author,
        SequenceStopAuthor.autopilot,
      );
      final system = sequenceStopDecisionOf(
        const SequencerStop.system(origin: 'rollback'),
      );
      expect(system?.author, SequenceStopAuthor.system);
      expect(system?.origin, 'rollback');
      expect(
        sequenceStopDecisionOf(const SequencerStop.system(origin: ''))?.origin,
        isNull,
      );
    });

    test('the cancellation row and a row with no stop name nobody', () {
      expect(sequenceStopDecisionOf(const SequencerStop.canceled()), isNull);
      expect(sequenceStopDecisionOf(null), isNull);
    });
  });

  group('sequenceStopTriggerDecision on a TriggerFired event', () {
    test('a ParkAndAbort fire names its trigger', () {
      expect(
        sequenceStopTriggerDecision(
          triggerId: 'weather_unsafe',
          triggerName: 'Weather Unsafe',
          action: SequencerTriggerAction.parkAndAbort,
        )?.originLabel,
        'the Weather Unsafe trigger',
      );
    });

    // A dither/autofocus/pause trigger fires mid-run and the run keeps going;
    // reading it as authorship would blame it for whatever ended the run an
    // hour later. "Abort" ends the run without parking and names nobody.
    test('a fire whose action does not park and end the run names nobody', () {
      for (final action in SequencerTriggerAction.values.where(
        (action) => action != SequencerTriggerAction.parkAndAbort,
      )) {
        expect(
          sequenceStopTriggerDecision(
            triggerId: 'focus_drift',
            triggerName: 'Focus Drift',
            action: action,
          ),
          isNull,
          reason: '$action does not park and end the run',
        );
      }
    });
  });

  group('sequenceStoppedMessage', () {
    test('the operator keeps the sentence that names the operator', () {
      expect(
        sequenceStoppedMessage(
          const SequenceStopDecision(SequenceStopAuthor.operatorPress),
        ),
        kSequenceStoppedByRequestMessage,
      );
    });

    test('the autopilot says autopilot', () {
      expect(
        sequenceStoppedMessage(
          const SequenceStopDecision(SequenceStopAuthor.autopilot),
        ),
        kSequenceStoppedByAutopilotMessage,
      );
    });

    test('a subsystem stop names the subsystem', () {
      expect(
        sequenceStoppedMessage(
          const SequenceStopDecision(
            SequenceStopAuthor.system,
            origin: 'disk-watchdog',
          ),
        ),
        'Stopped by the disk-space watchdog',
      );
    });

    // The whole point: no evidence means no claim. "Stopped" is the truth a
    // bare cancel notice carries; "Stopped by request" is an invented human.
    test('no evidence claims no cause', () {
      expect(sequenceStoppedMessage(null), kSequenceStoppedMessage);
      expect(
        sequenceStoppedMessage(null),
        isNot(kSequenceStoppedByRequestMessage),
      );
    });
  });
}
