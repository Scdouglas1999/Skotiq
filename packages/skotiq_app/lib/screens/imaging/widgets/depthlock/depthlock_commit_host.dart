import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import 'depthlock_geometry.dart';
import 'depthlock_goal_editor.dart';
import 'depthlock_presentation.dart';
import 'depthlock_region_layer.dart';
import 'depthlock_selection.dart';

/// What the last attempt to turn a region into a goal had to say, or null.
///
/// Lives in a provider because the attempt is owned by one host mounted once
/// for the whole screen, while the message belongs on whichever surface the
/// operator is looking at.
final depthLockRegionErrorProvider = StateProvider<String?>((ref) => null);

/// True while a committed region is being turned into a definition.
final depthLockRegionBusyProvider = StateProvider<bool>((ref) => false);

/// Re-open the region tool on [goal]'s rectangles, projected onto whichever
/// canvas is in front of the operator.
///
/// The rectangles are stored on the sky, so they come back axis-aligned to the
/// canvas they are re-drawn on — the same thing that happens to any region
/// drawn there, since the tool only makes axis-aligned boxes.
void startDepthLockRegionEdit(WidgetRef ref, DepthLockGoal goal) {
  final selection = ref.read(depthLockActiveSelectionProvider);
  final geometry = selection.geometry;
  if (geometry == null) {
    ref.read(depthLockRegionErrorProvider.notifier).state =
        'The image on screen has no plate solve, so this goal\'s region '
        'cannot be shown on it. Open a solved sub of the same target.';
    return;
  }
  final measurement = goal.definition.measurement;
  final structure = _boundsOf(measurement.region, geometry);
  final background = _boundsOf(measurement.background, geometry);
  if (structure == null || background == null) {
    ref.read(depthLockRegionErrorProvider.notifier).state =
        'This goal\'s region does not fall on the image that is on screen. '
        'Open a frame of the target it was marked on.';
    return;
  }
  ref.read(depthLockRegionErrorProvider.notifier).state = null;
  ref.read(depthLockRegionDraftProvider.notifier).load(
        structure: structure,
        background: background,
        frameCapturedAt: selection.frameCapturedAt,
      );
  ref.read(depthLockRegionEditTargetProvider.notifier).state = goal.id;
  ref.read(depthLockRegionToolActiveProvider.notifier).state = true;
}

Rect? _boundsOf(SkyRectangle rectangle, ReferenceGeometry geometry) {
  final corners = depthLockRectangleCorners(
    rectangle: rectangle,
    geometry: geometry,
  );
  if (corners == null || corners.isEmpty) return null;
  var bounds = Rect.fromPoints(corners.first, corners.first);
  for (final corner in corners.skip(1)) {
    bounds = bounds.expandToInclude(Rect.fromPoints(corner, corner));
  }
  return bounds;
}

/// Turns a finished region into a goal, wherever it was drawn.
///
/// Mounted exactly once for the Imaging screen rather than inside a panel: the
/// region tool works on two canvases and the DepthLock panel is only on one of
/// them, so a host that lived in the panel would miss every region marked on
/// the stack. It renders [child] unchanged and contributes no chrome of its
/// own.
class DepthLockRegionCommitHost extends ConsumerStatefulWidget {
  const DepthLockRegionCommitHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<DepthLockRegionCommitHost> createState() =>
      _DepthLockRegionCommitHostState();
}

class _DepthLockRegionCommitHostState
    extends ConsumerState<DepthLockRegionCommitHost> {
  @override
  Widget build(BuildContext context) {
    ref.listen<int>(depthLockRegionCommitProvider, (previous, next) {
      if (previous != null && next > previous) _onRegionCommitted();
    });
    return widget.child;
  }

  Future<void> _onRegionCommitted() async {
    final selection = ref.read(depthLockActiveSelectionProvider);
    final draft = ref.read(depthLockRegionDraftProvider);
    final structure = draft.structure;
    final background = draft.background;
    final editTargetId = ref.read(depthLockRegionEditTargetProvider);
    if (selection.referencePath == null ||
        structure == null ||
        background == null) {
      return;
    }
    final DepthLockGoal? editTarget = editTargetId == null
        ? null
        : (ref.read(depthLockGoalsProvider).valueOrNull ??
                const <DepthLockGoal>[])
            .where((goal) => goal.id == editTargetId)
            .firstOrNull;

    ref.read(depthLockRegionBusyProvider.notifier).state = true;
    ref.read(depthLockRegionErrorProvider.notifier).state = null;
    try {
      final scope = ref.backendScope();
      final Size? drawnOn = selection.imageSize;
      // The host anchors the region from its own record of the frame; this
      // side names the frame and the rectangles, nothing more.
      final anchored = await ref.read(depthLockAnchorProvider).anchor(
            DepthLockAnchorRequest(
              framePath: selection.referencePath!,
              capturedImageId: selection.capturedImageId,
              structure: _pixelRect(structure),
              background: _pixelRect(background),
              // The rectangles are in the pixels of whatever they were drawn
              // on, so that is the grid the reference has to be on.
              drawnOnWidth: drawnOn?.width.round(),
              drawnOnHeight: drawnOn?.height.round(),
              frameCapturedAt: draft.frameCapturedAt,
              projectId: ref.read(activeProjectIdProvider)?.toString(),
            ),
          );
      scope.ensureCurrent('the host was anchoring the region');
      final int? solvedRow = anchored.capturedImageId;
      // The host may have just solved the frame and kept the solve on its
      // row; the overlay reads that row to draw saved goals over the frame.
      if (solvedRow != null) {
        ref.invalidate(capturedImageWcsProvider(solvedRow));
      }
      final masters = _masterChoices(anchored);
      var definition = editTarget == null
          ? anchored.definition
          : depthLockDefinitionWithNewRegion(
              previous: editTarget.definition,
              fresh: anchored.definition,
            );
      definition = definition.copyWith(
        darkPath: masters.dark.path,
        flatPath: masters.flat.path,
      );
      if (!mounted) return;
      ref.read(depthLockRegionBusyProvider.notifier).state = false;
      final goal = await DepthLockGoalEditor.show(
        context,
        initialDefinition: definition,
        existing: editTarget,
        filterChoices: ref.read(activeEquipmentProfileProvider)?.filterNames ??
            const <String>[],
        dark: masters.dark,
        flat: masters.flat,
      );
      if (goal == null || !mounted) return;
      // The region is now the goal's, not a draft: leaving it drawn would
      // invite a second goal over the same structure.
      cancelDepthLockRegionTool(ref);
    } catch (error) {
      if (!mounted) return;
      ref.read(depthLockRegionBusyProvider.notifier).state = false;
      ref.read(depthLockRegionErrorProvider.notifier).state =
          userFacingError(error);
    }
  }

  static DepthLockPixelRect _pixelRect(Rect rect) => DepthLockPixelRect(
        x0: rect.left,
        y0: rect.top,
        x1: rect.right,
        y1: rect.bottom,
      );

  /// What the host's calibration library matched for the frame, described
  /// the way the editor shows it.
  ({DepthLockMasterChoice dark, DepthLockMasterChoice flat}) _masterChoices(
    DepthLockAnchoredGoal anchored,
  ) {
    final CalibrationMatchSet? matches = anchored.masters;
    if (matches == null) {
      // A library that cannot answer is not a reason to refuse the goal: the
      // editor asks for the two files instead, and says why it is asking.
      final reason = anchored.mastersIssue;
      return (
        dark: DepthLockMasterChoice(path: '', unmatchedReason: reason),
        flat: DepthLockMasterChoice(path: '', unmatchedReason: reason),
      );
    }
    // The library's own warnings (a hub not consulted, an unverified
    // dimension) are context, not the reason a master is missing. The
    // reason the operator needs is which acquisition nothing matched.
    final String unmatched = _describeUnmatched(
      anchored.definition.acquisition,
    );
    return (
      dark: _choice(matches.dark, 'No master dark in the library $unmatched'),
      flat: _choice(matches.flat, 'No master flat in the library $unmatched'),
    );
  }

  static String _describeUnmatched(AcquisitionSettings acquisition) {
    final parts = <String>[
      acquisition.instrument,
      QuantityFormat.exposure(acquisition.exposureSecs),
      if (acquisition.gain != null) 'gain ${acquisition.gain}',
      if (acquisition.ccdTempC != null)
        formatCelsius(acquisition.ccdTempC!, decimals: 0),
      'bin ${acquisition.binX}×${acquisition.binY}',
    ];
    return 'matches this sub (${parts.join(', ')}). Choose one.';
  }

  DepthLockMasterChoice _choice(CalibrationMatch? match, String? warning) {
    final path = match?.record.filePath;
    if (match == null || path == null || path.isEmpty) {
      return DepthLockMasterChoice(path: '', unmatchedReason: warning);
    }
    return DepthLockMasterChoice(
      path: path,
      summary: depthLockMasterSummary(match.record),
    );
  }
}
