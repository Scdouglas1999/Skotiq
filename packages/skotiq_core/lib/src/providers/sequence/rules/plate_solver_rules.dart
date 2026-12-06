import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/sequence/sequence_models.dart';
import '../../plate_solver_provider.dart';
import '../../profiles_provider.dart';
import '../sequence_validation.dart';
import '../../../models/sequence/validation/validation_issue.dart';

/// A sequence that centers on its target cannot run without a plate solver.
///
/// The executor already refuses this case
/// (`native/skotiq_native/sequencer/src/executor/start/preflight.rs`:
/// "This sequence centers on a target but no plate solver … was found"), but
/// nothing checked it BEFORE the run: pre-flight reported "Ready with
/// buried in History → Session summary.
///
/// An unknown solver state must not block a run that would have succeeded,
/// and must not pass as a solver found either: pre-flight notes that it was
/// not checked; the live check stays silent until the probe answers.
class PlateSolverForCenteringRule implements RefAwareSequenceValidator {
  @override
  String get name => 'PlateSolverForCentering';

  @override
  List<ValidationIssue> validate(Sequence sequence, ValidationContext ctx) {
    final centers = sequence.enabledNodes.any((node) => node is CenterNode);
    if (!centers) return const [];

    final ref = ctx.ref;
    final detection = ref.read(plateSolverDetectionProvider).valueOrNull;
    final preference = ref.read(plateSolverPreferenceProvider).valueOrNull;
    if (detection == null || preference == null) {
      return ctx.preflight ? const [_solverNotChecked] : const [];
    }
    if (detection.supports(preference.choice)) return const [];

    return const [
      ValidationIssue(
        severity: ValidationSeverity.error,
        category: ValidationCategory.equipment,
        title: 'No plate solver',
        description:
            'This sequence centers on its target, and no plate solver is '
            'installed or configured. The executor refuses to start, so the '
            'run would fail immediately.',
        resolutionHint:
            'Install ASTAP (with a star catalog) or astrometry.net, then set '
            'it up in Settings > Plate solving. Or disable the Center step.',
      ),
    ];
  }
}

const _solverNotChecked = ValidationIssue(
  severity: ValidationSeverity.info,
  category: ValidationCategory.equipment,
  title: 'Plate solver not checked',
  description:
      'The check for an installed plate solver did not answer, so it is not '
      'known whether the Center step can solve.',
  resolutionHint:
      'Open Settings > Plate solving to see the solver status, then run '
      'pre-flight again.',
);

/// Missing optics must be visible before the solver searches for the scale.
class PlateSolveFocalLengthRule implements RefAwareSequenceValidator {
  @override
  String get name => 'PlateSolveFocalLength';

  @override
  List<ValidationIssue> validate(Sequence sequence, ValidationContext ctx) {
    if (!sequence.enabledNodes.any((node) => node is CenterNode)) {
      return const [];
    }
    final profile = ctx.ref.read(activeEquipmentProfileProvider);
    final focal = profile?.effectiveFocalLength;
    if (focal != null && focal.isFinite && focal > 0) return const [];
    return const [
      ValidationIssue(
        severity: ValidationSeverity.warning,
        category: ValidationCategory.equipment,
        title: 'Plate Solve Focal Length Missing',
        description:
            'The active equipment profile has no valid focal length. '
            'Centering will need to determine the image scale, which can make '
            'solves slower or less reliable.',
        resolutionHint:
            'Set the effective focal length of the optical train '
            'in the equipment profile, including any reducer or Barlow.',
      ),
    ];
  }
}
