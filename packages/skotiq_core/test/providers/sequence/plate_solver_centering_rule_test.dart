// Driving the built bundle on 2026-09-09 with the "Mono LRGB M51" starter:
// pre-flight said "Ready with warnings", Start was enabled, and the run died
// after 0 s because the executor refuses a centering sequence with no plate
// solver. The reason was only readable three levels deep, in History →
// Session summary. Pre-flight has to say it BEFORE the run.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/plate_solver.dart';
import 'package:skotiq_core/src/models/sequence/sequence_models.dart';
import 'package:skotiq_core/src/providers/plate_solver_provider.dart';
import 'package:skotiq_core/src/providers/profiles_provider.dart';
import 'package:skotiq_core/src/models/equipment_profile_model.dart';
import 'package:skotiq_core/src/providers/sequence/rules/plate_solver_rules.dart';
import 'package:skotiq_core/src/providers/settings_provider.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';
import 'package:skotiq_core/src/providers/sequence/sequence_validation.dart';
import 'package:skotiq_core/src/models/sequence/validation/validation_issue.dart';

final _probeProvider = Provider<Ref>((ref) => ref);

class _Settings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

final _preflightProvider = Provider<SequenceValidatorService>((ref) {
  return SequenceValidatorService(
    ref: ref,
    syncRules: const [],
    refAwareRules: [PlateSolverForCenteringRule()],
    asyncRules: const [],
  );
});

ProviderContainer _containerWith({
  required AsyncValue<PlateSolverDetection> detection,
  PlateSolverChoice choice = PlateSolverChoice.auto,
}) {
  return ProviderContainer(
    overrides: [
      plateSolverDetectionProvider.overrideWith((ref) async {
        return detection.when(
          data: (d) => d,
          loading: () => Completer<PlateSolverDetection>().future,
          error: (e, _) => throw e,
        );
      }),
      plateSolverPreferenceProvider.overrideWith(
        (ref) async => PlateSolverPreference(choice: choice),
      ),
    ],
  );
}

/// A sequence whose only enabled node centers on the target.
Sequence _centeringSequence({bool enabled = true}) {
  const rootId = 'root';
  const centerId = 'center';
  return Sequence.create(
    name: 'M51',
    nodes: {
      rootId: InstructionSetNode(id: rootId, name: 'Sequence'),
      centerId: CenterNode(id: centerId, parentId: rootId, isEnabled: enabled),
    },
    rootNodeId: rootId,
  );
}

/// A Center step, itself enabled, inside a switched-off group.
Sequence _centeringInsideDisabledGroup() {
  const rootId = 'root';
  return Sequence.create(
    name: 'M51',
    nodes: {
      rootId: InstructionSetNode(
        id: rootId,
        name: 'Sequence',
        childIds: const ['group'],
      ),
      'group': InstructionSetNode(
        id: 'group',
        name: 'Disabled group',
        parentId: rootId,
        isEnabled: false,
        childIds: const ['center'],
      ),
      'center': CenterNode(id: 'center', parentId: 'group'),
    },
    rootNodeId: rootId,
  );
}

Sequence _plainSequence() {
  const rootId = 'root';
  return Sequence.create(
    name: 'Darks',
    nodes: {rootId: InstructionSetNode(id: rootId, name: 'Sequence')},
    rootNodeId: rootId,
  );
}

Future<List<ValidationIssue>> _run(
  ProviderContainer container,
  Sequence sequence,
) async {
  // Let the overridden futures settle so `valueOrNull` is populated.
  await container
      .read(plateSolverDetectionProvider.future)
      .catchError((_) => const PlateSolverDetection());
  await container.read(plateSolverPreferenceProvider.future);
  return PlateSolverForCenteringRule().validate(
    sequence,
    ValidationContext(container.read(_probeProvider)),
  );
}

void main() {
  for (final focal in [0.0, double.nan, double.infinity, 1000.0]) {
    test('centering discloses missing or invalid focal length ($focal)', () {
      final container = ProviderContainer(
        overrides: [
          activeEquipmentProfileProvider.overrideWithValue(
            EquipmentProfileModel(name: 'Imaging', focalLength: focal),
          ),
        ],
      );
      addTearDown(container.dispose);
      final issues = PlateSolveFocalLengthRule().validate(
        _centeringSequence(),
        ValidationContext(container.read(_probeProvider)),
      );
      if (focal.isFinite && focal > 0) {
        expect(issues, isEmpty);
      } else {
        expect(issues.single.severity, ValidationSeverity.warning);
      }
      expect(
        PlateSolveFocalLengthRule().validate(
          _centeringSequence(enabled: false),
          ValidationContext(container.read(_probeProvider)),
        ),
        isEmpty,
      );
    });
  }

  test(
    'a centering sequence with no solver is an ERROR, not a warning',
    () async {
      final container = _containerWith(
        detection: const AsyncValue.data(PlateSolverDetection()),
      );
      addTearDown(container.dispose);

      final issues = await _run(container, _centeringSequence());

      expect(issues, hasLength(1));
      expect(issues.single.severity, ValidationSeverity.error);
      expect(issues.single.title, 'No plate solver');
      expect(issues.single.description, contains('centers on its target'));
      expect(issues.single.resolutionHint, contains('ASTAP'));
    },
  );

  test('a Center step inside a switched-off group needs no solver', () async {
    final container = _containerWith(
      detection: const AsyncValue.data(PlateSolverDetection()),
    );
    addTearDown(container.dispose);

    final sequence = _centeringInsideDisabledGroup();
    expect(await _run(container, sequence), isEmpty);
    expect(await _run(container, _centeringSequence(enabled: false)), isEmpty);
    expect(sequence.enabledNodes.map((n) => n.id), ['root']);
  });

  test('an installed, cataloged ASTAP satisfies it', () async {
    final container = _containerWith(
      detection: const AsyncValue.data(
        PlateSolverDetection(
          astapPath: '/usr/bin/astap',
          catalogPath: '/usr/share/astap/d50',
        ),
      ),
    );
    addTearDown(container.dispose);

    expect(await _run(container, _centeringSequence()), isEmpty);
  });

  test('ASTAP without a catalog cannot solve, so it still errors', () async {
    final container = _containerWith(
      detection: const AsyncValue.data(
        PlateSolverDetection(astapPath: '/usr/bin/astap'),
      ),
      choice: PlateSolverChoice.astap,
    );
    addTearDown(container.dispose);

    expect(await _run(container, _centeringSequence()), hasLength(1));
  });

  test('a sequence that never centers is not blocked', () async {
    final container = _containerWith(
      detection: const AsyncValue.data(PlateSolverDetection()),
    );
    addTearDown(container.dispose);

    expect(await _run(container, _plainSequence()), isEmpty);
  });

  test('a DISABLED center node is not a reason to block', () async {
    final container = _containerWith(
      detection: const AsyncValue.data(PlateSolverDetection()),
    );
    addTearDown(container.dispose);

    expect(await _run(container, _centeringSequence(enabled: false)), isEmpty);
  });

  test('an unanswered probe never blocks a run that would have worked', () {
    final container = _containerWith(
      detection: const AsyncValue<PlateSolverDetection>.loading(),
    );
    addTearDown(container.dispose);

    // Deliberately NOT awaited: the detection future is still in flight.
    final issues = PlateSolverForCenteringRule().validate(
      _centeringSequence(),
      ValidationContext(container.read(_probeProvider)),
    );
    expect(issues, isEmpty);
  });

  test('pre-flight says an unanswered probe was not checked, without '
      'blocking', () {
    final container = _containerWith(
      detection: const AsyncValue<PlateSolverDetection>.loading(),
    );
    addTearDown(container.dispose);

    final issues = PlateSolverForCenteringRule().validate(
      _centeringSequence(),
      ValidationContext(container.read(_probeProvider), preflight: true),
    );
    expect(issues.single.severity, ValidationSeverity.info);
    expect(issues.single.title, 'Plate solver not checked');
  });

  test(
    'pre-flight waits for a probe that answers late and judges its answer',
    () async {
      final probe = Completer<PlateSolverDetection>();
      final container = ProviderContainer(
        overrides: [
          appSettingsProvider.overrideWith(_Settings.new),
          plateSolverDetectionProvider.overrideWith((ref) => probe.future),
          plateSolverPreferenceProvider.overrideWith(
            (ref) async => const PlateSolverPreference(),
          ),
        ],
      );
      addTearDown(container.dispose);

      final validation = container
          .read(_preflightProvider)
          .validate(_centeringSequence());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      probe.complete(const PlateSolverDetection());
      final result = await validation;

      expect(result.issues.single.title, 'No plate solver');
      expect(result.issues.single.severity, ValidationSeverity.error);
    },
  );
}
