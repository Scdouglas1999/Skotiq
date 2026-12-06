// The start-of-night setup strip under Tonight's header: one button per
// setup tool, in the order a night is set up, each with what it last saw.
// Once a run starts, or when the operator folds it, it shrinks to one line
// that still opens every tool.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../localization/skotiq_localizations.dart';
import '../../../router/app_routes.dart';
import '../../../services/connect_all_action.dart';
import '../data/session/setup_steps_provider.dart';
import '../night_control_contracts.dart';

/// What each step is called on its button.
String nightSetupStepLabel(SkotiqLocalizations l10n, NightSetupStepId id) =>
    l10n.text(switch (id) {
      NightSetupStepId.connect => 'nightSetupConnect',
      NightSetupStepId.cool => 'nightSetupCool',
      NightSetupStepId.polar => 'nightSetupPolar',
      NightSetupStepId.focus => 'nightSetupFocus',
      NightSetupStepId.center => 'nightSetupCenter',
      NightSetupStepId.guider => 'nightSetupGuider',
      NightSetupStepId.flats => 'nightSetupFlats',
    });

/// Each step's glyph, on its button and its tile.
IconData nightSetupStepIcon(NightSetupStepId id) => switch (id) {
      NightSetupStepId.connect => AppRoute.equipment.icon!,
      NightSetupStepId.cool => LucideIcons.thermometerSnowflake,
      NightSetupStepId.polar => AppRoute.polarAlignment.icon!,
      NightSetupStepId.focus => LucideIcons.focus,
      NightSetupStepId.center => LucideIcons.locateFixed,
      NightSetupStepId.guider => AppRoute.guiding.icon!,
      NightSetupStepId.flats => AppRoute.flatWizard.icon!,
    };

/// What pressing the step does, said before it is pressed.
String _opens(SkotiqLocalizations l10n, NightSetupTarget target) =>
    switch (target) {
      NightSetupConnectProfile() => l10n.text('nightSetupOpensConnect'),
      NightSetupRoute(:final route) => l10n.text(
          'nightSetupOpensScreen',
          params: <String, String>{
            'screen': route.label?.of(l10n) ?? route.path,
          },
        ),
      NightSetupTab(:final tab) => l10n.text(
          'nightSetupOpensTab',
          params: <String, String>{'tab': l10n.text(tab.labelKey)},
        ),
    };

/// Runs a step: opens its tool over Tonight, opens its tab, or connects the
/// profile's devices.
Future<void> runNightSetupStep(
  BuildContext context,
  WidgetRef ref,
  NightSetupTarget target,
) async {
  switch (target) {
    case NightSetupRoute(:final route):
      if (route.group != null) {
        GoRouter.maybeOf(context)?.go(route.path);
      } else {
        unawaited(GoRouter.maybeOf(context)?.push(route.path));
      }
    case NightSetupTab(:final tab):
      nightOpenPanelTab(ref, tab);
    case NightSetupConnectProfile():
      final profile = ref.read(activeEquipmentProfileProvider);
      if (profile == null) return;
      await runConnectAllForProfile(context, ref, profile);
  }
}

class NightSetupStrip extends ConsumerWidget {
  const NightSetupStrip({super.key});

  /// One step's width before the row scrolls instead of sharing the width.
  static const double minStepWidth = 148;

  static const double collapsedHeight = 32;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.skotiqColors;
    final l10n = context.l10n;
    final steps = ref.watch(nightSetupStepsProvider);
    final collapsed = ref.watch(nightSetupCollapsedProvider);

    void toggle() => unawaited(
          ref.read(nightSetupStripChoiceProvider.notifier).choose(
                night: ref.read(nightSetupNightProvider),
                collapsed: !collapsed,
                byDefault: ref.read(nightSetupCollapsedByDefaultProvider),
              ),
        );

    final toggleLabel =
        l10n.text(collapsed ? 'nightSetupShow' : 'nightSetupHide');
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.text('nightSetupTitle'),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border(bottom: BorderSide(color: colors.border)),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: SkotiqTokens.spaceMd,
            vertical: collapsed ? 0 : SkotiqTokens.spaceSm,
          ),
          child: Row(
            children: <Widget>[
              _ToggleButton(
                key: const ValueKey<String>('nightSetup.toggle'),
                collapsed: collapsed,
                label: toggleLabel,
                onPressed: toggle,
              ),
              const SizedBox(width: SkotiqTokens.spaceSm),
              Expanded(
                child: collapsed
                    ? _CollapsedRow(steps: steps)
                    : _ExpandedRow(steps: steps),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Setup" with the chevron that folds or opens the strip.
class _ToggleButton extends StatelessWidget {
  const _ToggleButton({
    super.key,
    required this.collapsed,
    required this.label,
    required this.onPressed,
  });

  final bool collapsed;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final radius = SkotiqTokens.borderRadiusButton;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        expanded: !collapsed,
        label: label,
        excludeSemantics: true,
        onTap: onPressed,
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            onTap: onPressed,
            hoverColor: colors.surfaceHover,
            child: SkotiqTouchTarget.hitBox(
              context,
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SkotiqTokens.spaceXs,
                  vertical: SkotiqTokens.spaceXs,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      collapsed
                          ? LucideIcons.chevronRight
                          : LucideIcons.chevronDown,
                      size: 14,
                      color: colors.textMuted,
                    ),
                    const SizedBox(width: SkotiqTokens.spaceXs),
                    Text(
                      context.l10n.text('nightSetupTitle'),
                      style: SkotiqTypography.labelStrongSm
                          .copyWith(color: colors.textPrimary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Color _toneColor(SkotiqColors colors, NightSetupTone tone) => switch (tone) {
      NightSetupTone.none => colors.textMuted,
      NightSetupTone.done => colors.success,
      NightSetupTone.active => colors.primary,
      NightSetupTone.attention => colors.warning,
    };

/// The step's glyph: a check once it is done, its tool's icon otherwise.
Widget _glyph(SkotiqColors colors, NightSetupStepVm step, double size) => Icon(
      step.tone == NightSetupTone.done
          ? LucideIcons.checkCircle2
          : nightSetupStepIcon(step.id),
      size: size,
      color: step.tone == NightSetupTone.none
          ? colors.textSecondary
          : _toneColor(colors, step.tone),
    );

/// The steps side by side, sharing the width, or scrolling at their
/// smallest width when the window is too narrow for all of them.
class _ExpandedRow extends StatelessWidget {
  const _ExpandedRow({required this.steps});

  final List<NightSetupStepVm> steps;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = SkotiqTokens.spaceSm;
        final textScale =
            MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.45);
        final minWidth = NightSetupStrip.minStepWidth * textScale;
        final share =
            (constraints.maxWidth - gap * (steps.length - 1)) / steps.length;
        final scrolls = share < minWidth;
        final width = scrolls ? minWidth : share;
        final row = Row(
          children: <Widget>[
            for (final (i, step) in steps.indexed) ...<Widget>[
              if (i > 0) const SizedBox(width: gap),
              SizedBox(width: width, child: _StepButton(step: step)),
            ],
          ],
        );
        return scrolls
            ? SingleChildScrollView(
                primary: false,
                scrollDirection: Axis.horizontal,
                child: row,
              )
            : row;
      },
    );
  }
}

class _StepButton extends ConsumerWidget {
  const _StepButton({required this.step});

  final NightSetupStepVm step;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.skotiqColors;
    final l10n = context.l10n;
    final label = nightSetupStepLabel(l10n, step.id);
    final state = step.state?.resolve(l10n);
    final radius = BorderRadius.circular(SkotiqTokens.radiusLg);
    final opens = _opens(l10n, step.target);
    return Tooltip(
      message: state == null ? opens : '$state\n$opens',
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: state == null ? label : '$label, $state',
        hint: opens,
        excludeSemantics: true,
        onTap: () => unawaited(runNightSetupStep(context, ref, step.target)),
        child: Material(
          key: ValueKey<String>('nightSetup.${step.id.name}'),
          color: colors.surfaceElevated,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            hoverColor: colors.surfaceHover,
            onTap: () =>
                unawaited(runNightSetupStep(context, ref, step.target)),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SkotiqTokens.spaceSm,
                vertical: SkotiqTokens.spaceXs + 2,
              ),
              child: Row(
                children: <Widget>[
                  _glyph(colors, step, 16),
                  const SizedBox(width: SkotiqTokens.spaceSm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          label,
                          style: SkotiqTypography.labelStrongSm
                              .copyWith(color: colors.textPrimary),
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (state != null)
                          Text(
                            state,
                            style: SkotiqTypography.captionSm.copyWith(
                              color: step.tone == NightSetupTone.none
                                  ? colors.textMuted
                                  : _toneColor(colors, step.tone),
                            ),
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The folded strip: every step still one click away, as its glyph and
/// name on a single line.
class _CollapsedRow extends ConsumerWidget {
  const _CollapsedRow({required this.steps});

  final List<NightSetupStepVm> steps;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.skotiqColors;
    final l10n = context.l10n;
    final radius = SkotiqTokens.borderRadiusButton;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: NightSetupStrip.collapsedHeight,
      ),
      child: SingleChildScrollView(
        primary: false,
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            for (final step in steps)
              Builder(
                builder: (context) {
                  final label = nightSetupStepLabel(l10n, step.id);
                  final state = step.state?.resolve(l10n);
                  final opens = _opens(l10n, step.target);
                  void run() =>
                      unawaited(runNightSetupStep(context, ref, step.target));
                  return Tooltip(
                    message: state == null ? opens : '$state\n$opens',
                    excludeFromSemantics: true,
                    child: Semantics(
                      button: true,
                      label: state == null ? label : '$label, $state',
                      hint: opens,
                      excludeSemantics: true,
                      onTap: run,
                      child: InkWell(
                        key: ValueKey<String>('nightSetup.${step.id.name}'),
                        borderRadius: radius,
                        hoverColor: colors.surfaceHover,
                        onTap: run,
                        child: SkotiqTouchTarget.hitBox(
                          context,
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: SkotiqTokens.spaceSm,
                              vertical: SkotiqTokens.spaceXs,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                _glyph(colors, step, 13),
                                const SizedBox(width: SkotiqTokens.spaceXs),
                                Text(
                                  label,
                                  style: SkotiqTypography.captionSm.copyWith(
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
