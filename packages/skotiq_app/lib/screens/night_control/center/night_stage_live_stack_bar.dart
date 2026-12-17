// The one bar over Tonight's live stack: which stack is shown (a filter, or
// the filters combined into color), how many frames joined it out of how many
// were tried, why the last one was turned away, how old its flats are, and one
// menu for the Darkroom and color actions.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../services/live_stack_color_provider.dart';
import '../../../services/live_stack_darkroom_provider.dart';
import '../../../widgets/live_stack/live_stack_color_view.dart';
import '../../../widgets/live_stack/live_stack_formatters.dart';

/// What the stack on screen holds: frames stacked out of those tried, its
/// integration, how well its frames align, why the newest frame turned away
/// was turned away, and the flat its frames were corrected with.
@immutable
class LiveStackTally {
  const LiveStackTally({
    required this.stacked,
    required this.attempted,
    required this.integrationSecs,
    this.residualPx,
    this.lastRejectReason,
    this.flat,
  });

  /// [stack]'s tally for what [choice] shows: the viewed filter's stack, or
  /// the stacks a color view combines, added together.
  factory LiveStackTally.of(
    LiveStackingState stack,
    LiveStackColorChoice choice,
  ) {
    final keys = choice.mode == LiveStackViewMode.single
        ? <String>{stack.viewedFilterKey}
        : () {
            final mapping = choice.resolve(liveMonoFilterKeys(stack));
            return <String>{
              for (final key in <String?>[
                mapping.red,
                mapping.green,
                mapping.blue,
                mapping.luminance,
              ])
                if (key != null) key,
            };
          }();
    final slots = <FilterStackSnapshot>[
      for (final key in keys)
        if (stack.filterStacks[key] case final slot?) slot,
    ];
    final stats = slots.isEmpty && keys.length == 1
        ? <LiveStackingStats>[stack.stats]
        : <LiveStackingStats>[for (final slot in slots) slot.stats];
    var stacked = 0;
    var attempted = 0;
    var integration = 0.0;
    for (final s in stats) {
      stacked += s.stackedFrameCount;
      // The reference frame counts as tried; a stack never reports fewer
      // tried than stacked, but a host that does is read as no rejects.
      attempted += s.totalFramesAttempted < s.stackedFrameCount
          ? s.stackedFrameCount
          : s.totalFramesAttempted;
      integration += s.totalIntegrationSecs;
    }
    // A frame a quality gate kept from the stacker never reaches its stats,
    // yet it was offered and left out all the same.
    for (final slot in slots) {
      attempted += slot.skippedFrames;
    }
    // A residual is the average over one stack's matches, so it is only
    // shown for one stack.
    final residual = stats.length == 1 && stats.single.stackedFrameCount > 1
        ? stats.single.avgAlignmentResidual
        : null;
    // The stats carry the reason on the host and on a linked client alike;
    // across a color view's stacks the newest one is shown.
    LiveStackingStats? rejected;
    for (final s in stats) {
      if (s.lastRejectReason == null) continue;
      final at = s.lastRejectedAt;
      final best = rejected?.lastRejectedAt;
      if (rejected == null ||
          (at != null && (best == null || at.isAfter(best)))) {
        rejected = s;
      }
    }
    // The oldest flat in use is the one worth knowing about.
    FlatReference? flat;
    for (final s in stats) {
      final f = s.flat;
      if (f == null) continue;
      if (flat == null || flatAge(f) > flatAge(flat)) flat = f;
    }
    return LiveStackTally(
      stacked: stacked,
      attempted: attempted,
      integrationSecs: integration,
      residualPx: residual != null && residual.isFinite ? residual : null,
      lastRejectReason: rejected?.lastRejectReason,
      flat: flat,
    );
  }

  final int stacked;

  /// Frames the stack tried, the stacked ones included.
  final int attempted;
  final double integrationSecs;

  /// The average distance, in pixels, between a stacked frame's stars and
  /// where its alignment put them; null when it means nothing.
  final double? residualPx;

  /// Why the newest frame turned away was turned away, in the stacker's
  /// words; null when none was, or when the host did not say.
  final String? lastRejectReason;

  /// The flat the stack's frames were corrected with, the oldest of a color
  /// view's; null when none was.
  final FlatReference? flat;

  int get rejected => attempted - stacked;

  /// "flats 38 d old", "flats from the same night"; null without a flat. The
  /// age stays in days: a flat's age is judged in nights, and "1mo" hides
  /// whether it is 31 or 59 of them.
  String? get flatText {
    final f = flat;
    if (f == null) return null;
    final age = flatAge(f);
    return age < const Duration(days: 1)
        ? 'flats from the same night'
        : 'flats ${age.inDays} d old';
  }

  /// "8 of 14 stacked".
  String get countText => '$stacked of $attempted stacked';

  @override
  bool operator ==(Object other) =>
      other is LiveStackTally &&
      other.stacked == stacked &&
      other.attempted == attempted &&
      other.integrationSecs == integrationSecs &&
      other.residualPx == residualPx &&
      other.lastRejectReason == lastRejectReason &&
      other.flat == flat;

  @override
  int get hashCode => Object.hash(
        stacked,
        attempted,
        integrationSecs,
        residualPx,
        lastRejectReason,
        flat,
      );
}

/// How long before the light the flats were taken; from now when the
/// light's time is unknown. Flats taken after the light read as zero.
Duration flatAge(FlatReference flat, {DateTime? now}) {
  final age = flat.ageAtLight ??
      (now ?? DateTime.now()).toUtc().difference(flat.takenTo);
  return age.isNegative ? Duration.zero : age;
}

/// The color views the stacks on hand can make, in the bar's order. The
/// current mode is kept even when it cannot be made yet, so the bar never
/// loses the selection the stage is showing.
List<LiveStackViewMode> liveStackColorModesAvailable(
  LiveStackingState stack,
  LiveStackViewMode current,
) {
  final keys = liveMonoFilterKeys(stack).toList(growable: false);
  bool makes(LiveStackViewMode mode) {
    final choice = LiveStackColorChoice(mode: mode);
    final wanted = choice.requested;
    final got = choice.resolve(keys);
    return ColorChannel.values.every(
      (channel) => wanted.at(channel) == null || got.at(channel) != null,
    );
  }

  return <LiveStackViewMode>[
    for (final mode in const <LiveStackViewMode>[
      LiveStackViewMode.rgb,
      LiveStackViewMode.lrgb,
      LiveStackViewMode.sho,
    ])
      if (mode == current || makes(mode)) mode,
    if (current == LiveStackViewMode.custom) LiveStackViewMode.custom,
  ];
}

enum _BarAction { liveDarkroom, openDarkroom, colorChannels, flat }

/// The bar along the bottom of Tonight's live stack. [fit] is shown while
/// the view is zoomed or panned; [openDarkroom] promotes the viewed stack,
/// null while a promotion is under way.
class NightLiveStackBar extends ConsumerWidget {
  const NightLiveStackBar({
    super.key,
    required this.onOpenDarkroom,
    required this.opening,
    this.onFit,
  });

  final VoidCallback onOpenDarkroom;

  /// A promotion to Darkroom is under way.
  final bool opening;

  /// Resets zoom and pan; null when the view is already fitted.
  final VoidCallback? onFit;

  /// Below this width the counts take their own line under the switch.
  static const double _oneLineFrom = 620;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stack = ref.watch(liveStackingProvider);
    final choice = ref.watch(liveStackColorChoiceProvider);
    final darkroom = ref.watch(liveStackDarkroomProvider);
    final isRemoteClient = ref.watch(isRemoteClientProvider);
    final colorUpdating = choice.mode != LiveStackViewMode.single &&
        ref.watch(liveStackColorImageProvider.select((i) => i.updating));
    final tally = LiveStackTally.of(stack, choice);

    final filters = stack.availableFilters;
    final modes = liveStackColorModesAvailable(stack, choice.mode);
    final single = choice.mode == LiveStackViewMode.single;
    final colorChoice = ref.read(liveStackColorChoiceProvider.notifier);
    // The filters, then the color views they make, with a hairline between.
    final switcher = Row(
      key: const ValueKey('night_live_stack_switch'),
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SegmentedControl(
          dense: true,
          semanticLabel: 'Filter stack shown',
          segments: <String>[
            for (final key in filters) liveStackFilterDisplayName(key),
          ],
          selectedIndex: single ? filters.indexOf(stack.viewedFilterKey) : -1,
          onSelected: (index) {
            colorChoice.state = LiveStackColorChoice(custom: choice.custom);
            ref
                .read(liveStackingProvider.notifier)
                .selectFilter(filters[index]);
          },
        ),
        if (modes.isNotEmpty) ...<Widget>[
          const _Hairline(),
          SegmentedControl(
            dense: true,
            semanticLabel: 'Color view shown',
            segments: <String>[
              for (final mode in modes)
                mode == LiveStackViewMode.custom ? 'Custom' : mode.label,
            ],
            selectedIndex: modes.indexOf(choice.mode),
            onSelected: (index) => colorChoice.state = LiveStackColorChoice(
              mode: modes[index],
              custom: choice.custom,
            ),
          ),
        ],
      ],
    );

    final showDarkroom = !isRemoteClient &&
        choice.mode == LiveStackViewMode.single &&
        stack.previewData != null;
    final menu = SkotiqMenuButton<_BarAction>(
      key: const ValueKey('night_live_stack_menu'),
      tooltip: 'Darkroom and color',
      size: IconButtonSize.sm,
      entries: <SkotiqMenuEntry<_BarAction>>[
        if (showDarkroom) ...<SkotiqMenuEntry<_BarAction>>[
          SkotiqMenuChoice(
            _BarAction.liveDarkroom,
            'Live Darkroom processing',
            icon: SkotiqIcons.aperture,
            checked: darkroom.enabled,
          ),
          SkotiqMenuChoice(
            _BarAction.openDarkroom,
            opening ? 'Opening in Darkroom…' : 'Open in Darkroom',
            icon: SkotiqIcons.externalLink,
            enabled: !opening,
          ),
          const SkotiqMenuDivider(),
        ],
        const SkotiqMenuChoice(
          _BarAction.colorChannels,
          'Color channels…',
          icon: SkotiqIcons.palette,
        ),
        if (tally.flatText
            case final flatText?) ...<SkotiqMenuEntry<_BarAction>>[
          const SkotiqMenuDivider(),
          SkotiqMenuChoice(
            _BarAction.flat,
            flatText[0].toUpperCase() + flatText.substring(1),
            subtitle: tally.flat!.fileName,
            tooltip: tally.flat!.path,
            enabled: false,
          ),
        ],
      ],
      onSelected: (action) => switch (action) {
        _BarAction.liveDarkroom => ref
            .read(liveStackDarkroomProvider.notifier)
            .setEnabled(!darkroom.enabled),
        _BarAction.openDarkroom => onOpenDarkroom(),
        _BarAction.colorChannels => _showColorChannels(context, ref),
        _BarAction.flat => null,
      },
    );
    final fit = onFit;
    final controls = <Widget>[
      if (fit != null)
        SkotiqIconButton(
          key: const ValueKey('night_live_stack_fit'),
          icon: SkotiqIcons.collapse,
          tooltip: 'Fit to the stage',
          size: IconButtonSize.sm,
          onPressed: fit,
        ),
      menu,
    ];
    final counts = _Counts(
      tally: tally,
      darkroom: showDarkroom && darkroom.enabled,
      colorUpdating: colorUpdating,
    );
    final reason = tally.lastRejectReason;
    final rejectLine =
        tally.rejected > 0 || reason != null ? _RejectLine(tally: tally) : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final oneLine = constraints.maxWidth >= _oneLineFrom;
        final scrollingSwitch = SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: switcher,
        );
        return Align(
          alignment: Alignment.bottomLeft,
          child: Glass(
            key: const ValueKey('night_live_stack_bar'),
            padding: const EdgeInsets.fromLTRB(
              SkotiqTokens.spaceXs,
              SkotiqTokens.spaceXs,
              SkotiqTokens.spaceXs,
              SkotiqTokens.spaceXs,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (oneLine)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Flexible(child: scrollingSwitch),
                      const _Hairline(),
                      Flexible(child: counts),
                      const SizedBox(width: SkotiqTokens.spaceXs),
                      ...controls,
                    ],
                  )
                else ...<Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(child: scrollingSwitch),
                      ...controls,
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      SkotiqTokens.spaceSm,
                      SkotiqTokens.spaceXs,
                      SkotiqTokens.spaceSm,
                      0,
                    ),
                    child: counts,
                  ),
                ],
                if (rejectLine != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      SkotiqTokens.spaceSm,
                      SkotiqTokens.spaceXs,
                      SkotiqTokens.spaceSm,
                      SkotiqTokens.spaceXs,
                    ),
                    child: rejectLine,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Opens the channel pickers on a custom mapping, starting from the color
  /// view on screen, or from RGB when a single filter is shown.
  Future<void> _showColorChannels(BuildContext context, WidgetRef ref) {
    final choice = ref.read(liveStackColorChoiceProvider);
    if (choice.mode != LiveStackViewMode.custom) {
      final keys = liveMonoFilterKeys(ref.read(liveStackingProvider));
      final from = choice.mode == LiveStackViewMode.single
          ? const LiveStackColorChoice(mode: LiveStackViewMode.rgb)
          : choice;
      ref.read(liveStackColorChoiceProvider.notifier).state =
          LiveStackColorChoice(
        mode: LiveStackViewMode.custom,
        custom: from.resolve(keys),
      );
    }
    return showDialog<void>(
      context: context,
      builder: (context) => const SkotiqDialog(
        title: 'Color channels',
        child: LiveStackColorControls(
          showMode: false,
          padding: EdgeInsets.zero,
        ),
      ),
    );
  }
}

class _Hairline extends StatelessWidget {
  const _Hairline();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 14,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: context.skotiqColors.borderHighlight,
    );
  }
}

/// "8 of 14 stacked · 4 min · residual 1.11 px".
class _Counts extends StatelessWidget {
  const _Counts({
    required this.tally,
    required this.darkroom,
    required this.colorUpdating,
  });

  final LiveStackTally tally;
  final bool darkroom;
  final bool colorUpdating;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final integration = formatLiveIntegration(tally.integrationSecs);
    final residual = tally.residualPx;
    final muted = TextStyle(color: colors.textMuted);
    final value = SkotiqTypography.withTabular(
      SkotiqTypography.monoSm.copyWith(color: colors.textPrimary),
    );
    return Tooltip(
      message: residual == null
          ? 'Frames stacked out of the frames this stack tried'
          : 'Frames stacked out of the frames this stack tried. Residual: '
              'how far, on average, stacked stars sit from where the '
              'alignment puts them.',
      child: Text.rich(
        key: const ValueKey('night_live_stack_counts'),
        TextSpan(
          children: <InlineSpan>[
            TextSpan(
              text: tally.countText,
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (integration != '—') ...<InlineSpan>[
              TextSpan(text: '  ·  ', style: muted),
              TextSpan(text: integration, style: value),
            ],
            if (residual != null) ...<InlineSpan>[
              TextSpan(text: '  ·  residual ', style: muted),
              TextSpan(text: '${residual.toStringAsFixed(2)} px', style: value),
            ],
            if (darkroom) TextSpan(text: '  ·  Live Darkroom', style: muted),
            if (colorUpdating) TextSpan(text: '  ·  Updating…', style: muted),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: SkotiqTypography.bodySm.copyWith(color: colors.textSecondary),
      ),
    );
  }
}

/// "6 rejected · Alignment residual too high: 3.80px (max 2.00px)".
class _RejectLine extends StatelessWidget {
  const _RejectLine({required this.tally});

  final LiveStackTally tally;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final reason = tally.lastRejectReason;
    final count = tally.rejected > 0 ? '${tally.rejected} rejected' : null;
    final text = <String>[
      if (count != null) count,
      if (reason != null) 'last: $reason',
    ].join('  ·  ');
    final line = Text(
      text,
      key: const ValueKey('night_live_stack_rejects'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: SkotiqTypography.captionSm.copyWith(color: colors.warning),
    );
    return reason == null ? line : Tooltip(message: reason, child: line);
  }
}
