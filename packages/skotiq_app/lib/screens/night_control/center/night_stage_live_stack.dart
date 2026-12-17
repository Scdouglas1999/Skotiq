import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../services/live_stack_darkroom_provider.dart';
import '../../../widgets/live_stack/live_stack_rgba_image.dart';
import '../../../widgets/image_preview/preview_viewport.dart';
import '../../../widgets/live_stack/stacked_image_source.dart';
import '../../../widgets/live_stack/live_stack_color_view.dart';
import '../../../services/live_stack_color_provider.dart';
import '../../../widgets/live_stack/live_stack_open_in_darkroom.dart';
import 'night_stage_live_stack_bar.dart';

/// Whether Night Control's stage shows the single captured sub or the active
/// per-filter live stack.
enum NightStageMode { sub, liveStack }

/// Selected preview mode for Night Control's stage.
final nightStageModeProvider = StateProvider<NightStageMode>(
  (ref) => NightStageMode.sub,
);

/// Observatory glass mode toggle (`Sub | Live stack`) shown on Night Control's
/// stage ONLY while live stacking is active or armed. Completely invisible when
/// live stacking is idle so users who don't use live stacking see zero extra
/// chrome.
///
/// Uses `.select(...)` so `Sub` mode never rebuilds on pixel updates.
class NightStageLiveStackModePill extends ConsumerWidget {
  const NightStageLiveStackModePill({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isActiveOrArmed = ref.watch(
      liveStackingProvider.select((s) => s.isActiveOrArmed),
    );
    if (!isActiveOrArmed) return const SizedBox.shrink();

    final mode = ref.watch(nightStageModeProvider);
    final colors = SkotiqColors.of(context);

    return Glass(
      key: const ValueKey('night_stage_mode_pill'),
      padding: const EdgeInsets.all(2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _ModeSegment(
            key: const ValueKey('night_stage_mode_sub'),
            label: 'Sub',
            selected: mode == NightStageMode.sub,
            colors: colors,
            onTap: () => ref.read(nightStageModeProvider.notifier).state =
                NightStageMode.sub,
          ),
          _ModeSegment(
            key: const ValueKey('night_stage_mode_live_stack'),
            // The count is the stack bar's, with its rejects beside it.
            label: 'Live stack',
            selected: mode == NightStageMode.liveStack,
            showLiveDot: true,
            colors: colors,
            onTap: () => ref.read(nightStageModeProvider.notifier).state =
                NightStageMode.liveStack,
          ),
        ],
      ),
    );
  }
}

class _ModeSegment extends StatelessWidget {
  const _ModeSegment({
    super.key,
    required this.label,
    required this.selected,
    required this.colors,
    required this.onTap,
    this.showLiveDot = false,
  });

  final String label;
  final bool selected;
  final SkotiqColors colors;
  final VoidCallback onTap;
  final bool showLiveDot;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? colors.primary.withValues(alpha: 0.22)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
          border: selected
              ? Border.all(color: colors.primary.withValues(alpha: 0.55))
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (showLiveDot) ...<Widget>[
              StatusDot(color: colors.success, live: true),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: SkotiqTypography.labelSm.copyWith(
                color: selected ? colors.textPrimary : colors.textSecondary,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Live-stack canvas inside Night Control's stage: the viewed filter's stack
/// (Live Darkroom's render when it is on, else the progressive auto-stretch
/// off the UI thread) or the filters combined into color, with zoom and pan,
/// under one bar that switches the stack and holds the Darkroom actions.
class NightStageLiveStackView extends ConsumerStatefulWidget {
  const NightStageLiveStackView({super.key});

  @override
  ConsumerState<NightStageLiveStackView> createState() =>
      _NightStageLiveStackViewState();
}

class _NightStageLiveStackViewState
    extends ConsumerState<NightStageLiveStackView> {
  double _zoom = 1.0;
  Offset _pan = Offset.zero;
  bool _isPromoting = false;

  static const double _inset = 10;

  void _applyZoom(double factor) {
    setState(() {
      _zoom = (_zoom * factor).clamp(0.25, 8.0);
    });
  }

  Future<void> _openInDarkroom(String filterKey) async {
    if (_isPromoting) return;
    await openLiveStackInDarkroom(
      context,
      ref,
      filterKey,
      setBusy: (busy) => setState(() => _isPromoting = busy),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = ref.watch(liveStackColorChoiceProvider).mode !=
        LiveStackViewMode.single;
    final hasStacks = ref.watch(
      liveStackingProvider.select((s) => s.filterStacks.isNotEmpty),
    );
    final zoomed = _zoom != 1.0 || _pan != Offset.zero;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (color)
          LiveStackColorCanvas(
            view: LiveStackCanvasView(
              zoom: _zoom,
              pan: _pan,
              onZoom: _applyZoom,
              onPan: (delta) => setState(() => _pan += delta),
            ),
          )
        else
          _singleFilter(context),
        if (hasStacks)
          Positioned(
            left: _inset,
            right: _inset,
            bottom: _inset,
            child: NightLiveStackBar(
              opening: _isPromoting,
              onOpenDarkroom: () => _openInDarkroom(
                ref.read(liveStackingProvider).viewedFilterKey,
              ),
              onFit: zoomed
                  ? () => setState(() {
                        _zoom = 1.0;
                        _pan = Offset.zero;
                      })
                  : null,
            ),
          ),
      ],
    );
  }

  Widget _singleFilter(BuildContext context) {
    final colors = context.skotiqColors;
    final stack = ref.watch(liveStackingProvider);
    final darkroom = ref.watch(liveStackDarkroomProvider);

    final activeKey = stack.viewedFilterKey;
    final hasPixels = stack.previewData != null &&
        stack.previewWidth > 0 &&
        stack.previewHeight > 0;
    final darkroomRender =
        hasPixels && darkroom.enabled && !darkroom.compareBeforeAfter
            ? darkroom.renderFor(activeKey)
            : null;
    final channels = hasPixels &&
            stack.previewData!.length >=
                stack.previewWidth * stack.previewHeight * 3
        ? 3
        : 1;

    Widget buildViewport(BuildContext context, ui.Image image) {
      return RepaintBoundary(
        child: PreviewViewport(
          image: image,
          zoomLevel: _zoom,
          panOffset: _pan,
          onZoomIn: () => _applyZoom(1.25),
          onZoomOut: () => _applyZoom(1 / 1.25),
          onPanUpdate: (delta) => setState(() => _pan += delta),
        ),
      );
    }

    if (!hasPixels) {
      return Center(
        child: SkotiqImageSurface(
          child: EmptyState(
            icon: SkotiqIcons.layers,
            title: 'Live stacking armed',
            body:
                'During a run, the host starts with tonight’s saved lights for '
                'this target. The next exposure joins its filter’s stack.',
            action: SkotiqButton(
              label: 'Back to sub',
              variant: ButtonVariant.secondary,
              size: ButtonSize.small,
              onPressed: () => ref.read(nightStageModeProvider.notifier).state =
                  NightStageMode.sub,
            ),
          ),
        ),
      );
    }
    if (darkroomRender != null) {
      return RgbaImageSource(
        rgba: darkroomRender.rgba,
        width: darkroomRender.width,
        height: darkroomRender.height,
        builder: buildViewport,
      );
    }
    return StackedImageSource(
      data: stack.previewData!,
      width: stack.previewWidth,
      height: stack.previewHeight,
      channels: channels,
      stretchAsync: ref.watch(stackedPreviewStretchAsyncProvider),
      filterKey: activeKey,
      revision:
          stack.activeFilterStack?.revision ?? stack.stats.stackedFrameCount,
      maxDimension: 1600,
      colors: colors,
      builder: buildViewport,
    );
  }
}
