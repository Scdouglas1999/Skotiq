// The manual-action bar under the frame: Snapshot, Loop, Autofocus, Solve &
// sync, Center, plus Dither and Flip during a run. The buttons and their
// gating come from the action controller. Every one of them only opens
// its panel tab, where the action itself starts. Each says which tab it
// opens and is outlined while that tab is open, so none reads as a button
// that did nothing.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/providers.dart'
    show
        isFlipInProgressProvider,
        linkedManualActionProvider,
        liveStackingProvider,
        polarAlignmentStateProvider;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../localization/skotiq_localizations.dart';
import '../../polar_alignment/polar_alignment_activity.dart';
import '../../../services/night_actions/night_action_controller.dart';
import '../../../services/run_control/run_control.dart';
import '../night_control_contracts.dart';
import '../night_control_layout.dart';
import '../night_control_shortcuts.dart' show kNightShortcutKeys;
import 'night_stage_live_stack.dart';

/// The action the window at the other end of the link is running, while it
/// is current; null when there is none.
ManualActionId? _linkedAction(WidgetRef ref) {
  final linked = ref.watch(linkedManualActionProvider);
  if (linked == null || !linked.isCurrent(DateTime.now())) {
    return null;
  }
  return ManualActionId.values
      .where((id) => id.name == linked.action)
      .firstOrNull;
}

class ManualActionBar extends ConsumerWidget {
  const ManualActionBar({super.key, this.leaveOut = const <ManualActionId>{}});

  /// Actions that have their own buttons beside the bar.
  final Set<ManualActionId> leaveOut;

  static const double height = 44;

  /// The top border takes one pixel from the buttons' available height.
  static double heightFor(BuildContext context) =>
      SkotiqTouchTarget.isTouch(context)
          ? SkotiqTokens.minTouchTarget + 1
          : height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.skotiqColors;
    final l10n = context.l10n;
    final density = NightControlDensity.maybeOf(context);
    final actions = ref.watch(nightManualActionsProvider);
    final state = ref.watch(nightActionStateProvider);
    final phase = ref.watch(nightRunPhaseProvider);
    final hideSubs = density?.hideActionSubLabels == true;
    final collapseHint = density?.collapseActionHint == true;

    final linked = state.isBusy ? null : _linkedAction(ref);
    // Polar alignment runs outside the plan and the action controller, so
    // neither knows about it; without this the bar said "Nothing is running"
    // through every alignment exposure.
    final polar = polarRunSummary(ref.watch(polarAlignmentStateProvider));
    final hint = ref.watch(isFlipInProgressProvider)
        ? l10n.text('nightActBusyFlip')
        : linked != null
            ? '${l10n.text(linked.busyKey)} · '
                '${l10n.text('nightActOtherWindow')}'
            : polar != null
                ? l10n.text('nightActPolarRunning', params: {'status': polar})
                // "Nothing is running" must not stand beside a running action.
                : state.isBusy && state.active != null && !phase.holdsRun
                    ? l10n.text(state.active!.busyKey)
                    : l10n.text(
                        phase.holdsRun ? 'nightActHint' : 'nightCtrHintIdle');
    final error = state.error?.resolve(l10n);
    final keys = <String>[
      for (final (key, what) in kNightShortcutKeys) '$key ${l10n.text(what)}',
    ].join(' · ');

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.text('nightCtrActionsLabel'),
      child: Container(
        height: heightFor(context),
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border(top: BorderSide(color: colors.border)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: SkotiqTokens.spaceSm),
        child: Row(
          children: <Widget>[
            Expanded(
              child: SingleChildScrollView(
                primary: false,
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: <Widget>[
                    for (final action in actions)
                      if (!leaveOut.contains(action.id)) ...<Widget>[
                        _ActionButton(action: action, hideSub: hideSubs),
                        const SizedBox(width: 6),
                      ],
                    const _LiveStackActionButton(),
                    const SizedBox(width: 6),
                    if (state.isBusy)
                      _CancelButton(
                        onPressed: () => unawaited(
                          ref.read(nightActionApiProvider).cancel(),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (error != null)
              _HintIcon(
                message: error,
                icon: LucideIcons.alertCircle,
                color: colors.error,
                collapsed: collapseHint,
              )
            else
              _HintIcon(
                message: hint,
                detail: l10n.text('nightKeysTitle', params: {'keys': keys}),
                icon: LucideIcons.info,
                color: linked != null || polar != null
                    ? colors.warning
                    : colors.textMuted,
                collapsed: collapseHint,
              ),
          ],
        ),
      ),
    );
  }
}

/// One action. Pressing it shows its panel tab and starts nothing. One that
/// cannot run now is muted and says why in its tooltip and semantics hint,
/// and still opens its tab.
class _ActionButton extends ConsumerWidget {
  const _ActionButton({required this.action, required this.hideSub});

  final ManualActionVm action;
  final bool hideSub;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final reason = action.enabled ? null : action.disabledReason?.resolve(l10n);
    final opens = l10n.text(
      'nightActOpensTab',
      params: <String, String>{'tab': l10n.text(action.id.panelTab.labelKey)},
    );
    return _BarButton(
      label: action.label.resolve(l10n),
      sub: hideSub ? null : action.sub?.resolve(l10n),
      note: reason == null ? opens : '$reason · $opens',
      face: action.running
          ? _BarFace.running
          : action.enabled
              ? _BarFace.normal
              : _BarFace.muted,
      // Outlined while its tab is the one open, so a press visibly lands
      // somewhere: the button and the tab light up together.
      showing: ref.watch(nightPanelTabProvider) == action.id.panelTab,
      onTap: () => nightOpenPanelTab(ref, action.id.panelTab),
    );
  }
}

class _CancelButton extends StatelessWidget {
  const _CancelButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => _BarButton(
        label: context.l10n.text('nightActCancel'),
        face: _BarFace.outlined,
        onTap: onPressed,
      );
}

enum _BarFace { normal, muted, running, outlined }

/// The face every button of the bar shares: the small button's height and
/// the button radius, a label with an optional muted sub-label.
class _BarButton extends StatelessWidget {
  const _BarButton({
    super.key,
    required this.label,
    required this.face,
    required this.onTap,
    this.sub,
    this.note,
    this.showing = false,
  });

  final String label;
  final String? sub;

  /// The tooltip and semantics hint.
  final String? note;
  final _BarFace face;

  /// Outlined in the primary color: what the button shows is on screen.
  final bool showing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final (Color fill, Color ink) = switch (face) {
      _BarFace.running => (
          colors.warning.withValues(alpha: SkotiqTokens.opacityStatusFill),
          colors.warning,
        ),
      _BarFace.normal => (colors.surfaceHover, colors.textPrimary),
      _BarFace.muted => (
          colors.surfaceHover.withValues(alpha: SkotiqTokens.opacityMuted),
          colors.textMuted,
        ),
      _BarFace.outlined => (Colors.transparent, colors.textPrimary),
    };
    final side = switch (face) {
      _BarFace.running => BorderSide(
          color: colors.warning.withValues(
            alpha: SkotiqTokens.opacityEmphasisBorder,
          ),
        ),
      _BarFace.outlined => BorderSide(color: colors.borderHighlight),
      _ when showing => BorderSide(
          color: colors.primary.withValues(
            alpha: SkotiqTokens.opacityEmphasisBorder,
          ),
        ),
      _ => BorderSide.none,
    };
    final sub = this.sub;
    final button = Semantics(
      button: true,
      enabled: true,
      label: sub == null ? label : '$label, $sub',
      hint: note,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: fill,
        shape: RoundedRectangleBorder(
          borderRadius: SkotiqTokens.borderRadiusButton,
          side: side,
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: SkotiqTokens.borderRadiusButton,
          child: ConstrainedBox(
            constraints: SkotiqTouchTarget.constraints(
              context,
              desktopExtent: SkotiqTokens.buttonHeightSm,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SkotiqTokens.buttonPaddingSm,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    label,
                    style: SkotiqTypography.labelStrongSm.copyWith(color: ink),
                  ),
                  if (sub != null) ...<Widget>[
                    const SizedBox(width: SkotiqTokens.spaceXs + 2),
                    Text(
                      sub,
                      style: SkotiqTypography.captionSm.copyWith(
                        color:
                            face == _BarFace.running ? ink : colors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final message = note;
    if (message == null) return button;
    return Tooltip(message: message, excludeFromSemantics: true, child: button);
  }
}

/// The bar's trailing note: the text itself, or an info icon carrying it in
/// a tooltip when the center column is narrow.
class _HintIcon extends StatelessWidget {
  const _HintIcon({
    required this.message,
    required this.icon,
    required this.color,
    required this.collapsed,
    this.detail,
  });

  final String message;

  /// A second line for the tooltip only (the keyboard keys).
  final String? detail;
  final IconData icon;
  final Color color;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final tip = detail == null ? message : '$message\n$detail';
    if (collapsed) {
      return Tooltip(
        message: tip,
        child: Semantics(
          label: message,
          excludeSemantics: true,
          child: Padding(
            padding: const EdgeInsets.only(left: SkotiqTokens.spaceSm),
            child: Icon(icon, size: 16, color: color),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(left: SkotiqTokens.spaceSm),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 280),
        child: Tooltip(
          message: tip,
          excludeFromSemantics: true,
          child: Text(
            message,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SkotiqTypography.captionSm.copyWith(color: color),
          ),
        ),
      ),
    );
  }
}

/// What the Live stack toggle does: arms live stacking and shows the stack
/// when it is idle, otherwise switches the stage between the latest sub and
/// the live stacks.
void nightToggleLiveStack(WidgetRef ref) {
  final activeOrArmed = ref.read(liveStackingProvider).isActiveOrArmed;
  final mode = ref.read(nightStageModeProvider.notifier);
  if (!activeOrArmed) {
    unawaited(ref.read(liveStackingProvider.notifier).arm());
    mode.state = NightStageMode.liveStack;
  } else {
    mode.state = mode.state == NightStageMode.liveStack
        ? NightStageMode.sub
        : NightStageMode.liveStack;
  }
}

/// Quiet opt-in Live Stack toggle in Night Control's action bar.
///
/// When idle, tapping arms live stacking and switches the stage to live stack
/// view. When already active or armed, tapping toggles the stage between the
/// latest single sub and the per-filter live stacks.
class _LiveStackActionButton extends ConsumerWidget {
  const _LiveStackActionButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeOrArmed = ref.watch(
      liveStackingProvider.select((s) => s.isActiveOrArmed),
    );
    final totalFrames = ref.watch(
      liveStackingProvider.select((s) => s.totalFramesAcrossFilters),
    );
    final showingStack = activeOrArmed &&
        ref.watch(nightStageModeProvider) == NightStageMode.liveStack;
    final label = activeOrArmed && totalFrames > 0
        ? 'Live stack ($totalFrames)'
        : 'Live stack';

    return _BarButton(
      key: const ValueKey('night_action_live_stack_btn'),
      label: label,
      note: activeOrArmed
          ? (showingStack
              ? 'Switch stage back to single sub view'
              : 'View active per-filter live stacks')
          : 'Arm live stacking to build per-filter live stacks as exposures arrive',
      face: _BarFace.normal,
      showing: showingStack,
      onTap: () => nightToggleLiveStack(ref),
    );
  }
}
