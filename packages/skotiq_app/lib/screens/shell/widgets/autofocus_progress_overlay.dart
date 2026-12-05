import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_app/utils/v_curve_chart_data.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../../utils/snackbar_helper.dart';

/// Non-blocking autofocus progress overlay that sits at the bottom-right
/// of the screen and shows live V-curve data as autofocus runs.
///
/// This overlay does not block interaction with the rest of the app.
/// It can be minimized and dismissed, and dragged except on a phone, where a
/// scroll swipe that starts on the pill would carry it up over the screen.
///
/// The ONE live focus V-curve surface in the app. Driven by
/// [autofocusOverlayProvider] (which assembles state from the
/// `AutofocusProgress` event stream) and mounted once in `app_shell.dart`, so
/// it floats above whatever screen is active for the duration of a run.
///
/// To show focus data inline on a screen, reuse this overlay and its provider;
/// do not fork a second V-curve chart, which would drift in behavior and
/// double the event wiring.
///
/// The chart is `skotiq_ui`'s [VCurveChart], which takes a list of series so
/// the focuser backlash calibration draws its two approach curves on shared
/// axes through the same code. Anything that needs a V-curve takes it from
/// there.
class AutofocusProgressOverlay extends ConsumerStatefulWidget {
  const AutofocusProgressOverlay({super.key});

  /// The minimized pill's height under a pointer; on a touch screen it is the
  /// touch minimum, so the pill's own buttons fit inside it.
  static const double minimizedPointerHeight = 40.0;

  /// The minimized pill's width under a pointer; on a touch screen it is
  /// wider, by what its finger-sized buttons take, so the progress label
  /// keeps its room.
  static const double minimizedPointerWidth = 200.0;
  static const double minimizedTouchWidth = 232.0;

  /// The minimized pill's width on [context]'s platform.
  static double minimizedWidth(BuildContext context) =>
      SkotiqTouchTarget.isTouch(context)
          ? minimizedTouchWidth
          : minimizedPointerWidth;

  /// The minimized pill's height on [context]'s platform.
  static double minimizedHeight(BuildContext context) =>
      SkotiqTouchTarget.isTouch(context)
          ? SkotiqTokens.minTouchTarget
          : minimizedPointerHeight;

  /// How far above the bottom of the content area the minimized pill's top
  /// edge rests, for anything floating in the same corner to stand above it.
  static double restingClearance(BuildContext context) =>
      ShellChromeMetrics.floatingOverlayBottomInset(
        context,
        useBottomNav: ShellLayout.of(context).usesBottomNavigation,
      ) +
      minimizedHeight(context);

  @override
  ConsumerState<AutofocusProgressOverlay> createState() =>
      _AutofocusProgressOverlayState();
}

class _AutofocusProgressOverlayState
    extends ConsumerState<AutofocusProgressOverlay>
    with SingleTickerProviderStateMixin {
  // Drag offset from bottom-right corner (dy clamped to shell chrome in build).
  Offset _offset = const Offset(SkotiqTokens.spaceLg, SkotiqTokens.spaceLg);
  bool _offsetInitialized = false;
  late AnimationController _pulseController;

  static const double _expandedWidth = 360.0;
  static const double _expandedHeight = 320.0;

  /// Below this card height the chart keeps [_compactChartHeight] and the
  /// card's content scrolls, rather than squeezing the chart to nothing (a
  /// phone on its side has about 300 dp of content height).
  static const double _roomyHeight = 240.0;
  static const double _compactChartHeight = 120.0;

  /// The space kept between the card and the content area's edges.
  static const double _edgeMargin = SkotiqTokens.spaceSm;

  /// On a phone the window starts as the minimized pill, because expanded it
  /// covers most of whatever screen is open; this is whether the operator
  /// has opened it since.
  bool _phoneExpanded = false;

  bool _minimized(BuildContext context, AutofocusOverlayState overlay) =>
      Responsive.isPhone(context) ? !_phoneExpanded : overlay.isMinimized;

  void _toggleMinimized() {
    if (Responsive.isPhone(context)) {
      setState(() => _phoneExpanded = !_phoneExpanded);
    } else {
      ref.read(autofocusOverlayProvider.notifier).toggleMinimized();
    }
  }

  @override
  void initState() {
    super.initState();
    // NOT started here. This overlay is mounted once in the app shell, so it is
    // alive on EVERY screen for the whole session and its State is never
    // disposed. Repeating unconditionally keeps a ticker scheduling a frame on
    // every vsync forever — the app never idles and every screen runs at a
    // degraded framerate — to animate an icon that is only ever built while an
    // autofocus run is in progress. The pulse is started/stopped in build()
    // from the real run state, matching _SequenceIndicator in the status bar.
    _pulseController = AnimationController(
      vsync: this,
      duration: SkotiqTokens.durationShimmer,
    );
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_offsetInitialized) return;
    _offsetInitialized = true;
    final useBottomNav = ShellLayout.of(context).usesBottomNavigation;
    // With the bottom nav the pill starts bottom-LEFT: bottom-right is where
    // a screen's floating add button sits (Sequencer), and the pill now sits
    // as low as it.
    final screenWidth = MediaQuery.sizeOf(context).width;
    _offset = Offset(
      useBottomNav
          ? math.max(
              SkotiqTokens.spaceLg,
              screenWidth -
                  AutofocusProgressOverlay.minimizedWidth(context) -
                  SkotiqTokens.spaceLg,
            )
          : SkotiqTokens.spaceLg,
      ShellChromeMetrics.floatingOverlayBottomInset(
        context,
        useBottomNav: useBottomNav,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final overlayState = ref.watch(autofocusOverlayProvider);

    // Only pulse while the overlay is actually on screen showing a live run;
    // otherwise hold the controller still so a shell-mounted, invisible overlay
    // does not schedule a frame every vsync for the life of the app.
    if (overlayState.isVisible && overlayState.isRunning) {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
    } else if (_pulseController.isAnimating) {
      _pulseController.stop();
    }

    if (!overlayState.isVisible) {
      return const SizedBox.shrink();
    }

    // The card is sized against the content area it floats in, not the
    // window: the bottom bar, the mini bar and the banners all take height
    // from it. The inner Stack hit-tests only the card, so the rest of the
    // area stays the screen's.
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, area) => Stack(
          children: [_card(context, overlayState, area.biggest)],
        ),
      ),
    );
  }

  Widget _card(
    BuildContext context,
    AutofocusOverlayState overlayState,
    Size area,
  ) {
    final colors = SkotiqColors.of(context);
    final isMinimized = _minimized(context, overlayState);
    final useBottomNav = ShellLayout.of(context).usesBottomNavigation;
    final minBottomInset = ShellChromeMetrics.floatingOverlayBottomInset(
      context,
      useBottomNav: useBottomNav,
      margin: 0,
    );

    final width = math.min(
      isMinimized
          ? AutofocusProgressOverlay.minimizedWidth(context)
          : _expandedWidth,
      math.max(0.0, area.width - _edgeMargin),
    );
    final bottom = math.max(
      minBottomInset,
      math.min(_offset.dy, area.height - _edgeMargin),
    );
    final height = isMinimized
        ? AutofocusProgressOverlay.minimizedHeight(context)
        : math.max(
            0.0,
            math.min(_expandedHeight, area.height - bottom - _edgeMargin),
          );
    final phone = Responsive.isPhone(context);

    return Positioned(
      // Kept on screen, off the edge, when the pill opens wider than where it
      // was dragged.
      right: _offset.dx.clamp(
        0.0,
        math.max(0.0, area.width - width - _edgeMargin),
      ),
      bottom: math.max(0.0, math.min(bottom, area.height - height)),
      child: GestureDetector(
        onPanUpdate: phone
            ? null
            : (details) {
                // Drag range, floored against its own start: a short
                // viewport (the overlay plus the bottom-nav inset taller
                // than the screen) would otherwise invert these bounds and
                // throw out of the drag handler.
                final maxDx = math.max(0.0, area.width - width);
                final maxDy = math.max(minBottomInset, area.height - height);
                setState(() {
                  _offset = Offset(
                    (_offset.dx - details.delta.dx).clamp(0, maxDx),
                    (_offset.dy - details.delta.dy)
                        .clamp(minBottomInset, maxDy),
                  );
                });
              },
        child: AnimatedContainer(
          duration: SkotiqTokens.durationSmooth,
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
            border: Border.all(
              color: overlayState.isRunning
                  ? colors.primary.withValues(alpha: SkotiqTokens.opacityMuted)
                  : colors.border,
            ),
            boxShadow: [
              BoxShadow(
                color: ImageOverlayColors.shadow.withValues(
                  alpha: SkotiqTokens.opacityStrong,
                ),
                blurRadius: SkotiqTokens.spaceMd,
                offset: const Offset(0, SkotiqTokens.spaceXs),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: isMinimized
              ? _buildMinimized(colors, overlayState)
              : _buildExpanded(colors, overlayState),
        ),
      ),
    );
  }

  Widget _buildMinimized(
      SkotiqColors colors, AutofocusOverlayState overlayState) {
    return Semantics(
      button: true,
      enabled: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleMinimized,
          child: Padding(
            padding: const EdgeInsets.only(
              left: SkotiqTokens.spaceMd,
              right: SkotiqTokens.spaceXs,
            ),
            child: Row(
              children: [
                if (overlayState.isRunning)
                  AnimatedBuilder(
                    animation: _pulseController,
                    builder: (context, child) {
                      return Icon(
                        LucideIcons.focus,
                        size: SkotiqTokens.iconSm,
                        color: Color.lerp(
                          colors.primary,
                          colors.primary.withValues(
                            alpha: SkotiqTokens.opacityDisabled,
                          ),
                          _pulseController.value,
                        ),
                      );
                    },
                  )
                else
                  Icon(
                    LucideIcons.focus,
                    size: SkotiqTokens.iconSm,
                    color: overlayState.result != null
                        ? colors.success
                        : colors.textMuted,
                  ),
                const SizedBox(width: SkotiqTokens.spaceSm),
                Expanded(
                  child: Text(
                    overlayState.isRunning
                        ? 'AF: ${overlayState.currentPoint}/${overlayState.totalPoints}'
                        : (overlayState.result != null
                            ? 'AF: HFR ${overlayState.result!.bestHfr.toStringAsFixed(2)}'
                            : 'AF: ${overlayState.status}'),
                    style: SkotiqTypography.labelQuiet.copyWith(
                      color: colors.textPrimary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                _buildCloseButton(colors, overlayState),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildExpanded(
      SkotiqColors colors, AutofocusOverlayState overlayState) {
    final chart = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SkotiqTokens.spaceMd,
        vertical: SkotiqTokens.spaceXs,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: colors.surfaceAlt,
          borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
        ),
        child: overlayState.vcurvePoints.isEmpty
            ? Center(
                child: overlayState.isRunning
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SkotiqMark(
                            motion: SkotiqMarkMotion.loading,
                            size: SkotiqTokens.iconMd,
                          ),
                          const SizedBox(height: SkotiqTokens.spaceSm),
                          Text(
                            'Waiting for data...',
                            style: SkotiqTypography.overline.copyWith(
                              color: colors.textMuted,
                              fontWeight: FontWeight.w400,
                              letterSpacing: 0,
                            ),
                          ),
                        ],
                      )
                    : Text(
                        'No data',
                        style: SkotiqTypography.overline.copyWith(
                          color: colors.textMuted,
                          fontWeight: FontWeight.w400,
                          letterSpacing: 0,
                        ),
                      ),
              )
            : VCurveChart(
                density: VCurveChartDensity.compact,
                series: [
                  VCurveSeries(
                    points: overlayState.vcurvePoints.toChartSamples(),
                    color: colors.primary,
                    label: 'Autofocus',
                    vertexPosition: overlayState.result?.bestPosition,
                    vertexColor: colors.success,
                    highlightLatest: overlayState.isRunning,
                  ),
                ],
                focusRange: overlayState.focusRange?.toChartRange(),
              ),
      ),
    );

    final footer = <Widget>[
      _buildStatsRow(colors, overlayState),
      if (overlayState.isRunning && overlayState.totalPoints > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SkotiqTokens.spaceMd,
            0,
            SkotiqTokens.spaceMd,
            SkotiqTokens.spaceXs,
          ),
          child: SkotiqProgressBar(
            value: overlayState.currentPoint / overlayState.totalPoints,
            style: SkotiqProgressStyle.thin,
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(
          SkotiqTokens.spaceMd,
          0,
          SkotiqTokens.spaceMd,
          SkotiqTokens.spaceSm,
        ),
        child: Text(
          overlayState.status,
          style: SkotiqTypography.overline.copyWith(
            color: overlayState.hasError ? colors.error : colors.textMuted,
            fontWeight: FontWeight.w400,
            letterSpacing: 0,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ];

    // The chart takes the room the card has, or, on a card too short for
    // that (and while the card grows open), keeps a readable height and the
    // content scrolls.
    return LayoutBuilder(
      builder: (context, constraints) {
        final title = _buildTitleBar(colors, overlayState);
        if (constraints.maxHeight >= _roomyHeight) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [title, Expanded(child: chart), ...footer],
          );
        }
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              title,
              SizedBox(height: _compactChartHeight, child: chart),
              ...footer,
            ],
          ),
        );
      },
    );
  }

  Widget _buildTitleBar(
      SkotiqColors colors, AutofocusOverlayState overlayState) {
    return Container(
      // Holds the icon buttons, which reach the touch minimum on a touch
      // screen.
      constraints: BoxConstraints(
        minHeight: SkotiqTouchTarget.minExtent(
          context,
          desktopExtent: SkotiqTokens.space3xl,
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: SkotiqTokens.spaceSm),
      decoration: BoxDecoration(
        color: colors.surfaceAlt,
        border: Border(
          bottom: BorderSide(color: colors.border),
        ),
      ),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: SkotiqTokens.spaceSm),
            child: overlayState.isRunning
                ? SkotiqSpinner(
                    size: SkotiqTokens.iconXs,
                    color: colors.primary,
                  )
                : Icon(
                    LucideIcons.focus,
                    size: SkotiqTokens.iconXs,
                    color: overlayState.result != null
                        ? colors.success
                        : colors.textMuted,
                  ),
          ),
          Expanded(
            child: Text(
              'Autofocus',
              style: SkotiqTypography.labelSm.copyWith(
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SkotiqIconButton(
            icon: LucideIcons.minus,
            tooltip: 'Minimize',
            size: IconButtonSize.sm,
            onPressed: _toggleMinimized,
          ),
          _buildCloseButton(colors, overlayState),
        ],
      ),
    );
  }

  Widget _buildStatsRow(
      SkotiqColors colors, AutofocusOverlayState overlayState) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SkotiqTokens.spaceMd,
        vertical: SkotiqTokens.spaceXs,
      ),
      child: Row(
        children: [
          _StatBadge(
            label: 'Point',
            value: overlayState.totalPoints > 0
                ? '${overlayState.currentPoint}/${overlayState.totalPoints}'
                : '--',
            colors: colors,
          ),
          const SizedBox(width: SkotiqTokens.spaceSm),
          _StatBadge(
            label: 'HFR',
            value: overlayState.currentHfr > 0
                ? overlayState.currentHfr.toStringAsFixed(2)
                : '--',
            colors: colors,
          ),
          const SizedBox(width: SkotiqTokens.spaceSm),
          _StatBadge(
            label: 'Best',
            value: overlayState.bestHfr > 0
                ? overlayState.bestHfr.toStringAsFixed(2)
                : '--',
            colors: colors,
            highlight: true,
          ),
          const SizedBox(width: SkotiqTokens.spaceSm),
          _StatBadge(
            label: 'Stars',
            value:
                overlayState.starCount > 0 ? '${overlayState.starCount}' : '--',
            colors: colors,
          ),
        ],
      ),
    );
  }

  Widget _buildCloseButton(
    SkotiqColors colors,
    AutofocusOverlayState overlayState,
  ) {
    if (overlayState.isRunning) {
      // Cancel stops the sweep; the X only puts the panel away.
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildCancelButton(),
          SkotiqIconButton(
            icon: LucideIcons.x,
            tooltip: 'Hide panel',
            size: IconButtonSize.sm,
            onPressed: () => ref.read(autofocusOverlayProvider.notifier).hide(),
          ),
        ],
      );
    }
    return SkotiqIconButton(
      icon: LucideIcons.x,
      tooltip: 'Dismiss',
      size: IconButtonSize.sm,
      onPressed: () => ref.read(autofocusOverlayProvider.notifier).dismiss(),
    );
  }

  Widget _buildCancelButton() {
    return SkotiqIconButton(
      icon: LucideIcons.square,
      tooltip: 'Cancel autofocus',
      size: IconButtonSize.sm,
      onPressed: () {
        unawaited(
          ref.read(deviceServiceProvider).cancelAutofocus().catchError((
            Object error,
          ) {
            if (mounted) {
              context.showErrorSnackBar(
                'Could not cancel autofocus: ${userFacingError(error)}',
              );
            }
          }),
        );
      },
    );
  }
}

class _StatBadge extends StatelessWidget {
  final String label;
  final String value;
  final SkotiqColors colors;
  final bool highlight;

  const _StatBadge({
    required this.label,
    required this.value,
    required this.colors,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(SkotiqTokens.spaceXs),
        decoration: highlight
            ? SkotiqDecorations.emphasisSurface(
                colors.primary,
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
              )
            : BoxDecoration(
                color: colors.surfaceAlt,
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
              ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: SkotiqTypography.overline.copyWith(
                color: colors.textMuted,
                fontWeight: FontWeight.w400,
                letterSpacing: 0,
              ),
              maxLines: 1,
            ),
            Text(
              value,
              style: SkotiqTypography.labelStrongSm.copyWith(
                color: highlight ? colors.primary : colors.textPrimary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}
