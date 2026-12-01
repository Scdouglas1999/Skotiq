// A target's Moon-separation constraint holds it while the Moon is up, at
// least 10 % lit and nearer than the constraint allows: the same gate the
// TargetScheduler step applies, from the same scorer. Separation is what
// NINA and SGP gate on.
import 'package:flutter_test/flutter_test.dart';

import 'package:skotiq_core/src/models/scheduler/integration_goal.dart';
import 'package:skotiq_core/src/models/scheduler/scheduler_decision.dart';
import 'package:skotiq_core/src/models/scheduler/target_constraint.dart';
import 'package:skotiq_core/src/models/sequence/sequence_models.dart';
import 'package:skotiq_core/src/services/scheduler/scheduler_engine.dart';
import '../../fakes/sky_target_scoring.dart';

class _NullSink implements SchedulerSequenceSink {
  @override
  Future<void> dispatchSequence(Sequence sequence) async {}
  @override
  Future<void> pauseSequence() async {}
  @override
  Future<void> resumeSequence() async {}
  @override
  Future<void> stopSequence() async {}
  @override
  Future<void> parkForEndOfNight() async {}
  @override
  Future<void> releaseSequenceOwnership() async {}
}

const _site = SchedulerSite(
  latitudeDegrees: 40.0,
  longitudeDegrees: -75.0,
  localOffset: Duration(hours: -5),
);

/// 2026-01-26 02:00 UTC: the Moon stands 42 degrees up, 49 % lit, at RA
/// 2.06 h / Dec +17.2.
final _moonUp = DateTime.utc(2026, 1, 26, 2);

/// 2026-05-11 04:00 UTC: the Moon is 31 degrees below the horizon, 37 % lit.
final _moonDown = DateTime.utc(2026, 5, 11, 4);

SchedulerCandidate _candidate({
  required int id,
  required String name,
  required double raHours,
  required double decDegrees,
  List<TargetConstraint> constraints = const [],
}) {
  return SchedulerCandidate(
    targetId: id,
    name: name,
    raHours: raHours,
    decDegrees: decDegrees,
    userPriority: 5,
    goals: const <IntegrationGoal>[],
    capturedCounts: const <int>[],
    constraints: constraints,
    horizonProfiles: const {},
    availableFilters: const ['L'],
    isMosaicTarget: false,
  );
}

Future<Map<int, TargetScore>> _scoreAll(
  List<SchedulerCandidate> candidates, {
  DateTime? at,
}) async {
  final now = at ?? _moonUp;
  final engine = SchedulerEngine(
    scorer: skyScorer,
    site: _site,
    sequenceSink: _NullSink(),
    candidateLoader: () async => candidates,
    clock: () => now,
  );
  await engine.start();
  final decision = engine.lastDecision!;
  // scoredCandidates carries EVERY evaluated target, eligible or not — the
  // hardConstraintFailed flag and rejectionReasons live on it.
  final byId = {for (final s in decision.scoredCandidates) s.targetId: s};
  await engine.dispose();
  return byId;
}

void main() {
  // A target at RA 9 h / Dec +45 stands 50 degrees up, 88 degrees from the
  // Moon, at the first instant, and 34 degrees up, 140 degrees from the
  // Moon, at the second, so altitude never rejects it: only the separation
  // gate can.
  const highRaHours = 9.0;
  const highDec = 45.0;
  const moonRaHours = 2.06;
  const moonDec = 17.16;

  SchedulerCandidate withMinSeparation({
    required double raHours,
    required double decDegrees,
    required double minDeg,
    bool enabled = true,
  }) {
    return _candidate(
      id: 1,
      name: 'T',
      raHours: raHours,
      decDegrees: decDegrees,
      constraints: [
        TargetConstraint(
          targetId: 1,
          kind: TargetConstraintKind.moonSeparationMin,
          moonSeparationMinDeg: minDeg,
          enabled: enabled,
        ),
      ],
    );
  }

  bool rejectedForMoon(TargetScore s) =>
      s.rejectionReasons.any((r) => r.contains('moon separation'));

  test('a target closer than the minimum separation is rejected', () async {
    // 88 degrees of separation, gate at 100.
    final scores = await _scoreAll([
      withMinSeparation(
        raHours: highRaHours,
        decDegrees: highDec,
        minDeg: 100.0,
      ),
    ]);

    final score = scores[1]!;
    expect(score.hardConstraintFailed, isTrue);
    expect(
      rejectedForMoon(score),
      isTrue,
      reason: 'reasons were ${score.rejectionReasons}',
    );
    // Nothing else rejected it: this target is 50 degrees up.
    expect(score.rejectionReasons.length, 1);
  });

  test('a Moon below the horizon holds no target', () async {
    // 140 degrees of separation from a set Moon, gate at 150.
    final scores = await _scoreAll([
      withMinSeparation(
        raHours: highRaHours,
        decDegrees: highDec,
        minDeg: 150.0,
      ),
    ], at: _moonDown);

    expect(
      scores[1]!.hardConstraintFailed,
      isFalse,
      reason: 'reasons were ${scores[1]!.rejectionReasons}',
    );
  });

  test(
    'the same target passes when it clears the minimum separation',
    () async {
      final scores = await _scoreAll([
        withMinSeparation(
          raHours: highRaHours,
          decDegrees: highDec,
          minDeg: 60.0,
        ),
      ]);

      expect(scores[1]!.hardConstraintFailed, isFalse);
      expect(rejectedForMoon(scores[1]!), isFalse);
    },
  );

  test(
    'a target sitting on the moon is rejected by a modest 30 deg gate',
    () async {
      final scores = await _scoreAll([
        withMinSeparation(
          raHours: moonRaHours,
          decDegrees: moonDec,
          minDeg: 30.0,
        ),
      ]);

      expect(
        rejectedForMoon(scores[1]!),
        isTrue,
        reason: 'reasons were ${scores[1]!.rejectionReasons}',
      );
    },
  );

  test('a disabled separation constraint is not evaluated', () async {
    final scores = await _scoreAll([
      withMinSeparation(
        raHours: highRaHours,
        decDegrees: highDec,
        minDeg: 179.0,
        enabled: false,
      ),
    ]);

    expect(rejectedForMoon(scores[1]!), isFalse);
    expect(scores[1]!.hardConstraintFailed, isFalse);
  });

  test('the payload survives a storage round-trip', () {
    const c = TargetConstraint(
      targetId: 9,
      kind: TargetConstraintKind.moonSeparationMin,
      moonSeparationMinDeg: 45.0,
    );
    final restored = TargetConstraint.fromRow(
      id: 1,
      targetId: 9,
      kindName: c.kind.name,
      payloadJson: c.encodePayload(),
      enabled: true,
    );
    expect(restored.kind, TargetConstraintKind.moonSeparationMin);
    expect(restored.moonSeparationMinDeg, 45.0);
  });
}
