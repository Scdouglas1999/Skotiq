import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/backend/device_types.dart';
import '../../../models/equipment/equipment_models.dart';
import '../../../models/imaging/imaging_models.dart' show FrameType;
import '../../../models/sequence/sequence_models.dart';
import '../../../utils/device_id.dart';
import '../../equipment_provider.dart';
import '../../profiles_provider.dart';
import '../../settings_provider.dart';
import '../../../settings/dither_cadence.dart';
import '../sequence_validation.dart';
import '../sequencer_defaults.dart';
import '../../../models/sequence/validation/validation_issue.dart';

/// Cross-checks the device types required by enabled nodes against the
/// currently-connected equipment.
///
/// Strict map between [DeviceType] and connection state:
///   * camera — error if missing
///   * mount — error if missing (only when there are slewing/tracking nodes)
///   * focuser — error if missing (only when there are autofocus nodes)
///   * filter wheel — warning if missing (some users image without one)
///   * guider — warning if missing (per-node warnings on the actual guider
///     nodes, plus a high-level message if any node requires it)
///   * rotator — info if missing
///   * dome — info if missing
class EquipmentConnectionRule implements RefAwareSequenceValidator {
  @override
  String get name => 'EquipmentConnection';

  @override
  List<ValidationIssue> validate(Sequence sequence, ValidationContext ctx) {
    final required = <DeviceType>{};
    for (final node in sequence.enabledNodes) {
      required.addAll(node.requiredDevices);
    }
    if (required.isEmpty) return const [];

    final issues = <ValidationIssue>[];
    final ref = ctx.ref;

    bool isConnected(DeviceConnectionState s) =>
        s == DeviceConnectionState.connected;

    if (required.contains(DeviceType.camera)) {
      final cs = ref.read(cameraStateProvider);
      if (!isConnected(cs.connectionState)) {
        issues.add(
          const ValidationIssue(
            severity: ValidationSeverity.error,
            category: ValidationCategory.equipment,
            title: 'No Camera Connected',
            description: 'This sequence requires a camera to capture images.',
            resolutionHint: 'Connect a camera in the Equipment panel.',
          ),
        );
      }
    }

    if (required.contains(DeviceType.mount)) {
      final ms = ref.read(mountStateProvider);
      if (!isConnected(ms.connectionState)) {
        issues.add(
          const ValidationIssue(
            severity: ValidationSeverity.error,
            category: ValidationCategory.equipment,
            title: 'No Mount Connected',
            description:
                'This sequence includes slewing or tracking operations that require a mount.',
            resolutionHint: 'Connect a mount in the Equipment panel.',
          ),
        );
      }
    }

    if (required.contains(DeviceType.focuser)) {
      final fs = ref.read(focuserStateProvider);
      if (!isConnected(fs.connectionState)) {
        issues.add(
          const ValidationIssue(
            severity: ValidationSeverity.error,
            category: ValidationCategory.equipment,
            title: 'No Focuser Connected',
            description:
                'This sequence includes autofocus operations that require a focuser.',
            resolutionHint: 'Connect a focuser in the Equipment panel.',
          ),
        );
      }
    }

    if (required.contains(DeviceType.filterWheel)) {
      final fws = ref.read(filterWheelStateProvider);
      if (!isConnected(fws.connectionState)) {
        issues.add(
          const ValidationIssue(
            severity: ValidationSeverity.warning,
            category: ValidationCategory.equipment,
            title: 'No Filter Wheel Connected',
            description:
                'This sequence includes filter changes that require a filter wheel.',
            resolutionHint: 'Connect a filter wheel in the Equipment panel.',
          ),
        );
      }
    }

    if (required.contains(DeviceType.guider)) {
      final gs = ref.read(guiderStateProvider);
      if (!isConnected(gs.connectionState)) {
        // Per-node warnings carry an affectedNodeId, so the tree borders
        // highlight the nodes that need the guider AND the pre-flight list
        // names them. A top-level summary on top of those was the SAME
        // missing guider counted twice — identical hint and all — which
        // inflated the "N warnings" badge. It is emitted only as a fallback,
        // when no enabled node could be attributed.
        //
        // The remediation follows the guider actually in hand — see
        // [_guiderResolutionHint].
        final hint = _guiderResolutionHint(gs);
        final perNode = <ValidationIssue>[];
        for (final node in sequence.enabledNodes) {
          if (!node.requiredDevices.contains(DeviceType.guider)) continue;
          perNode.add(
            ValidationIssue(
              severity: ValidationSeverity.warning,
              category: ValidationCategory.equipment,
              title: 'Guider Not Connected',
              description:
                  '${node.name} requires a guider but none is connected.',
              affectedNodeId: node.id,
              resolutionHint: hint,
            ),
          );
        }
        if (perNode.isEmpty) {
          issues.add(
            ValidationIssue(
              severity: ValidationSeverity.warning,
              category: ValidationCategory.equipment,
              title: 'No Guider Connected',
              description:
                  'This sequence includes guiding or dithering operations '
                  'that require a guider.',
              resolutionHint: hint,
            ),
          );
        } else {
          issues.addAll(perNode);
        }
      }
    }

    if (required.contains(DeviceType.rotator)) {
      final rs = ref.read(rotatorStateProvider);
      if (!isConnected(rs.connectionState)) {
        issues.add(
          const ValidationIssue(
            severity: ValidationSeverity.info,
            category: ValidationCategory.equipment,
            title: 'No Rotator Connected',
            description: 'This sequence includes rotator operations.',
            resolutionHint: 'Connect a rotator in the Equipment panel.',
          ),
        );
      }
    }

    if (required.contains(DeviceType.dome)) {
      // Dome state is not yet a first-class provider; surface an info note
      // rather than silently skipping the check.
      issues.add(
        const ValidationIssue(
          severity: ValidationSeverity.info,
          category: ValidationCategory.equipment,
          title: 'Dome Operations Present',
          description:
              'This sequence includes dome operations. Cannot verify dome connection at edit time.',
          resolutionHint:
              'Verify the dome is connected before starting the sequence.',
        ),
      );
    }

    return issues;
  }
}

/// Refuses, per Autofocus step, a designated autofocus filter with no filter
/// wheel connected: the run sends every Autofocus the filter from Settings >
/// Autofocus, and its start check refuses a filtered autofocus with no wheel.
class AutofocusFilterWithoutWheelRule implements RefAwareSequenceValidator {
  @override
  String get name => 'AutofocusFilterWithoutWheel';

  @override
  List<ValidationIssue> validate(Sequence sequence, ValidationContext ctx) {
    final filter = ctx.ref.read(autofocusSettingsProvider).autofocusFilterName;
    if (filter.trim().isEmpty) return const [];
    final wheel = ctx.ref.read(filterWheelStateProvider);
    if (wheel.connectionState == DeviceConnectionState.connected) {
      return const [];
    }
    return [
      for (final node in sequence.enabledNodes)
        if (node is AutofocusNode)
          ValidationIssue(
            severity: ValidationSeverity.error,
            category: ValidationCategory.equipment,
            title: 'Autofocus filter needs a filter wheel',
            description:
                '${node.name} focuses through the ${filter.trim()} '
                'filter set in Settings > Autofocus, but no filter wheel is '
                'connected, so the run will not start.',
            affectedNodeId: node.id,
            resolutionHint:
                'Connect the filter wheel, or clear the '
                'autofocus filter in Settings > Autofocus.',
          ),
    ];
  }
}

/// Warns, per step, when light frames are set to dither and no guider is
/// connected: the run takes them undithered. Dither nodes are
/// [EquipmentConnectionRule]'s; this covers a burst's "dither every".
class DitherWithoutGuiderRule implements RefAwareSequenceValidator {
  @override
  String get name => 'DitherWithoutGuider';

  @override
  List<ValidationIssue> validate(Sequence sequence, ValidationContext ctx) {
    final guider = ctx.ref.read(guiderStateProvider);
    if (guider.connectionState == DeviceConnectionState.connected) {
      return const [];
    }
    final settings = ctx.ref.read(appSettingsProvider).valueOrNull;
    final issues = <ValidationIssue>[];
    void warn(SequenceNode node, int every) => issues.add(
      ValidationIssue(
        severity: ValidationSeverity.warning,
        category: ValidationCategory.equipment,
        title: 'Frames Will Not Be Dithered',
        description:
            '${node.name} dithers every $every '
            'frame${every == 1 ? '' : 's'}, but no guider is connected, so '
            'its frames are taken undithered.',
        affectedNodeId: node.id,
        resolutionHint:
            '${_guiderResolutionHint(guider)} Or set Dither every to 0 for '
            'this step.',
      ),
    );
    for (final node in sequence.enabledNodes) {
      switch (node) {
        case ExposureNode(frameType: FrameType.light, :final count):
          final every = ditherCadenceFor(node, settings);
          if (every != null && every < count) warn(node, every);
        case SmartExposureNode(:final plans):
          final every = plans
              .map((plan) => plan.ditherEvery ?? 0)
              .where((every) => every > 0)
              .fold<int?>(null, (a, b) => a == null || b < a ? b : a);
          if (every != null) warn(node, every);
        default:
          break;
      }
    }
    return issues;
  }
}

/// Remediation text for a missing guider, routed to the panel that can
/// actually connect the guider [gs] refers to.
///
/// Only PHD2 has a Connect button on the Guiding panel (it has to launch and
/// socket into an external process). Every other backend — including the
/// built-in multi-star guider this build ships — is connected from Equipment,
/// where the Guiding panel's own button sends you.
String _guiderResolutionHint(GuiderState gs) {
  final id = gs.deviceId;
  if (id == null) {
    return 'Connect a guider in the Equipment panel. The built-in '
        'multi-star guider, or PHD2.';
  }
  if (isPhd2DeviceId(id)) return 'Connect to PHD2 in the Guiding panel.';
  final name = gs.deviceName;
  return name == null
      ? 'Connect the selected guider in the Equipment panel.'
      : 'Connect $name in the Equipment panel.';
}

/// A target's rotation when no rotator turns the camera to it. With a
/// rotator on the profile that is not connected, the run cannot reach the
/// angle: a warning. With no rotator on the profile, the angle is the framing
/// the operator set the camera to by hand: a note, never a warning.
class RotatorRotationConflictRule implements RefAwareSequenceValidator {
  @override
  String get name => 'RotatorRotationConflict';

  @override
  List<ValidationIssue> validate(Sequence sequence, ValidationContext ctx) {
    final issues = <ValidationIssue>[];
    final rotatorState = ctx.ref.read(rotatorStateProvider);
    final connected =
        rotatorState.connectionState == DeviceConnectionState.connected;
    if (connected) return const [];
    final profileRotator = ctx.ref
        .read(activeEquipmentProfileProvider)
        ?.rotatorId
        ?.trim();
    final hasRotator = profileRotator != null && profileRotator.isNotEmpty;

    for (final target in sequence.targetHeaders) {
      final rotation = target.rotation;
      // A null or 0° rotation requests no rotation at all — it never needs a
      // rotator (0° = leave the camera at its current angle). Auto-built (Plan
      // Tonight) targets request no rotation, but carry a spurious 0.0 from
      // persistence/serialization defaults; warning on that is noise. Only a
      // genuinely non-zero target angle requires a connected rotator.
      if (rotation == null || rotation.abs() < 0.01) continue;
      final angle = rotation.toStringAsFixed(1);
      issues.add(
        hasRotator
            ? ValidationIssue(
                severity: ValidationSeverity.warning,
                category: ValidationCategory.equipment,
                title: 'Rotator Not Connected',
                description:
                    'Target "${target.targetName}" specifies rotation ($angle°) '
                    "but the profile's rotator is not connected.",
                affectedNodeId: target.id,
                resolutionHint:
                    'Connect the rotator or remove the rotation setting.',
              )
            : ValidationIssue(
                severity: ValidationSeverity.info,
                category: ValidationCategory.equipment,
                title: 'Camera angle set by hand',
                description:
                    'Target "${target.targetName}" is framed at $angle°. With no '
                    'rotator on the profile, Skotiq does not turn the camera; '
                    'set the camera to this angle by hand.',
                affectedNodeId: target.id,
                resolutionHint:
                    'Plate solves report the angle the camera is at.',
              ),
      );
    }
    return issues;
  }
}

/// Says that the run refocuses on its own: every run started from this app
/// gets the interval autofocus trigger from Settings, whether or not the plan
/// has an Autofocus step, and the plan shows nothing of it.
class IntervalAutofocusRule implements RefAwareSequenceValidator {
  @override
  String get name => 'IntervalAutofocus';

  @override
  List<ValidationIssue> validate(Sequence sequence, ValidationContext ctx) {
    final takesLights = sequence.enabledNodes.any(
      (node) => switch (node) {
        ExposureNode(frameType: FrameType.light) => true,
        SmartExposureNode() => true,
        _ => false,
      },
    );
    if (!takesLights) return const [];
    // The executor arms no autofocus trigger without a focuser.
    if (ctx.ref.read(focuserStateProvider).connectionState !=
        DeviceConnectionState.connected) {
      return const [];
    }
    final frames = ctx.ref
        .read(sequencerDefaultsProvider)
        .autofocusIntervalFrames;
    final minutes =
        ctx.ref.read(appSettingsProvider).valueOrNull?.autoFocusEveryMinutes ??
        0;
    final cadences = [
      if (frames > 0) '$frames frame${frames == 1 ? '' : 's'}',
      if (minutes > 0) '$minutes min',
    ];
    if (cadences.isEmpty) return const [];
    return [
      ValidationIssue(
        severity: ValidationSeverity.info,
        category: ValidationCategory.settings,
        title: 'Interval autofocus is on',
        description:
            'The run refocuses every ${cadences.join(' or ')}'
            '${cadences.length > 1 ? ', whichever comes first,' : ''} '
            'in addition to any Autofocus step in the plan.',
        resolutionHint:
            'Change or turn it off (0) in Settings > Sequencer > Auto focus.',
        code: 'interval_autofocus_active',
      ),
    ];
  }
}
