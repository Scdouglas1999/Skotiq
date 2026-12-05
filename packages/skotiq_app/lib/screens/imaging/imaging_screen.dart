import 'dart:math' as math;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import '../../services/manual_capture_controller.dart';
import '../../utils/snackbar_helper.dart';
import '../../utils/transient_bottom_inset.dart';
import 'widgets/fullscreen_image_viewer.dart';
import 'widgets/imaging_capture_bar.dart';
import 'widgets/imaging_preview_toolbar.dart';
import 'widgets/imaging_view_prefs.dart';
import 'widgets/imaging_session_frames.dart';
import 'widgets/depthlock/depthlock_commit_host.dart';
import 'widgets/depthlock/depthlock_hint.dart';
import 'widgets/depthlock/depthlock_selection.dart'
    show DepthLockCanvas, depthLockCanvasProvider;
import 'widgets/live_stack/live_stack_side_panel.dart';
import 'widgets/live_stack_canvas.dart';
import 'widgets/depthlock/depthlock_region_layer.dart'
    show depthLockRegionToolActiveProvider;
import 'widgets/imaging_side_panel.dart';
import 'widgets/imaging_status_strip.dart';
import 'widgets/live_preview_area.dart';
import 'widgets/meridian_flip_countdown_banner.dart';
import 'widgets/uncalibrated_frames_banner.dart';
import '../../widgets/image_preview/preview_display_scale.dart'
    show previewFitScaleProvider;
import '../../tours/tour_target.dart';

part 'imaging_screen/imaging_screen_actions.dart';

/// The Imaging screen's top-level tabs (06 §Imaging).
enum ImagingTab {
  /// The viewer: canvas, glass HUD, capture bar, side panel.
  liveView(label: 'Live view', icon: SkotiqIcons.image),

  /// The live stacker, promoted here from a side-panel tab.
  liveStack(label: 'Live stack', icon: SkotiqIcons.layers),

  /// Every frame this session has captured.
  sessionFrames(label: 'Session frames', icon: SkotiqIcons.history);

  const ImagingTab({required this.label, required this.icon});

  final String label;
  final IconData icon;
}

class ImagingScreen extends ConsumerStatefulWidget {
  const ImagingScreen({super.key});

  @override
  ConsumerState<ImagingScreen> createState() => _ImagingScreenState();
}

class _ImagingScreenState extends ConsumerState<ImagingScreen> {
  ImagingTab _tab = ImagingTab.liveView;

  /// The page header's `panel-right` toggle.
  bool _sidePanelCollapsed = false;

  /// The controller of a snapshot or loop this screen started, so leaving
  /// the screen stops it: a capture must not keep exposing after its Stop
  /// control goes.
  ManualCaptureController? _startedCapture;

  bool get _isLooping => ref.read(manualLoopStatusProvider).looping;

  /// A frame is being taken: a manual snapshot, or an exposure the other
  /// end of the link (or a sequence) is running.
  bool get _isSingleCapture =>
      ref.read(manualCaptureControllerProvider).isSnapshot ||
      (!_isLooping && ref.read(cameraStateProvider).isExposing);

  bool get _isSavingCapture =>
      ref.read(manualCaptureControllerProvider).snapshotPreviewReady;

  bool get _isStoppingCapture =>
      ref.read(manualCaptureControllerProvider).isStopping ||
      ref.read(manualLoopStatusProvider).stopping;

  /// Measured lift, in logical pixels, that a floating snackbar needs in order
  /// to clear the capture controls this layout is showing — the distance from
  /// their top edge to the bottom of the window, not their own height (the
  /// shell pins a status bar below this screen inside the same Scaffold). See
  /// [MeasuredBottomInsetReporter]. Zero until the first layout reports back.
  double _captureBarHeight = 0;

  void _setCaptureBarHeight(double height) {
    if (!mounted || _captureBarHeight == height) return;
    setState(() => _captureBarHeight = height);
  }

  @override
  void initState() {
    super.initState();
    // Initialize the annotation service to set up the image listener.
    // This must happen on first frame to have access to ref.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initializeAnnotationService();
    });
  }

  @override
  void dispose() {
    // Stopped after the unmount, since stopping changes state this screen
    // still watches.
    final startedCapture = _startedCapture;
    if (startedCapture != null) scheduleMicrotask(startedCapture.stop);
    super.dispose();
  }

  void _selectSection(ImagingSection section) {
    if (section == ref.read(selectedImagingSectionProvider)) return;
    ref.read(selectedImagingSectionProvider.notifier).state = section;
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(syncExposureFromProfileProvider);

    // The loop and any exposure in flight decide what Snapshot and Loop
    // offer, in this window and the one at the other end of the link.
    ref.watch(manualLoopStatusProvider);
    ref.watch(manualCaptureControllerProvider);
    ref.watch(cameraStateProvider.select((s) => s.isExposing));

    final colors = context.skotiqColors;
    final selectedSection = ref.watch(selectedImagingSectionProvider);
    // The kept light frames: what Session frames shows as kept (flats and
    // darks of the night are not session frames).
    final frameCount = ref.watch(
      recentSessionFramesProvider.select(
        (frames) => frames
            .where((frame) => frame.settings.frameType == FrameType.light)
            .length,
      ),
    );
    final liveStackFrames = ref.watch(
      liveStackingProvider.select((s) => s.totalFramesAcrossFilters),
    );
    final narrow = ShellLayout.of(context).narrowWindow;

    // Snapshot / Loop / Exposure live in a bar pinned near the bottom of this
    // screen, and floating snackbars anchor to the same edge — so an error
    // toast drew an opaque bar across the lower half of the two most important
    // buttons on the screen. Declare the bar's measured height so every
    // snackbar raised from this subtree sits above it instead of on top of it.
    // Published through the notifier as well as the tree: this screen raises
    // its own "Capture failed: …" toast from `_ImagingScreenActions`, whose
    // context is the ImagingScreen element — an ANCESTOR of this widget — so an
    // inherited-only lookup returned null and the toast landed on top of
    // Snapshot / Loop, the exact defect this declaration exists to prevent.
    return DepthLockRegionCommitHost(
      child: TransientBottomInsetPublisher(
        inset: _captureBarHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            PageHeader(
              icon: SkotiqIcons.camera,
              title: 'Imaging',
              tabs: AdaptiveTabBar(
                key: TourTarget.imagingTabBar.key,
                horizontalPadding: 0,
                tabs: <AdaptiveTab>[
                  for (final ImagingTab tab in ImagingTab.values)
                    AdaptiveTab(
                      label: tab.label,
                      icon: tab.icon,
                      count: tab == ImagingTab.sessionFrames && frameCount > 0
                          ? '$frameCount'
                          : tab == ImagingTab.liveStack && liveStackFrames > 0
                              ? '$liveStackFrames'
                              : null,
                    ),
                ],
                selectedIndex: _tab.index,
                onSelected: (int index) {
                  final tab = ImagingTab.values[index];
                  setState(() => _tab = tab);
                  // A region belongs to the canvas it is drawn on, so the tab is
                  // what decides which frame DepthLock is talking about.
                  ref.read(depthLockCanvasProvider.notifier).state =
                      tab == ImagingTab.liveStack
                          ? DepthLockCanvas.liveStack
                          : DepthLockCanvas.liveView;
                },
              ),
              actions: <Widget>[
                if (narrow)
                  SkotiqIconButton(
                    icon: SkotiqIcons.expand,
                    tooltip: 'Immersive',
                    tooltipPosition: SkotiqTooltipPosition.bottom,
                    onPressed: _openImmersive,
                  )
                else
                  SkotiqButton(
                    label: 'Immersive',
                    icon: SkotiqIcons.expand,
                    size: PageHeader.actionButtonSize,
                    variant: ButtonVariant.ghost,
                    onPressed: _openImmersive,
                  ),
                if (_tab == ImagingTab.liveView ||
                    (_tab == ImagingTab.liveStack && !narrow))
                  SkotiqIconButton(
                    icon: LucideIcons.panelRight,
                    tooltip: _sidePanelCollapsed
                        ? 'Show the controls panel'
                        : 'Hide the controls panel',
                    tooltipPosition: SkotiqTooltipPosition.bottom,
                    selected: !_sidePanelCollapsed,
                    onPressed: () => setState(
                      () => _sidePanelCollapsed = !_sidePanelCollapsed,
                    ),
                  ),
              ],
              // Where the shell has no instrument bar (04 §5), the 28 px strip
              // under the header is where the rig's state lives.
              bottom: ShellLayout.of(context).hasInstrumentBar
                  ? null
                  : const ImagingStatusStrip(),
            ),

            // Meridian-flip banner, for a flip that needs attention only
            // (under ten minutes, or imminent). A calm countdown is the chip
            // in the viewer toolbar; with nothing urgent this is zero height
            // and never pushes the canvas down.
            const MeridianFlipCountdownBanner(),

            // Captured lights that auto-calibration keeps uncalibrated, and
            // why; zero height while calibration works.
            const UncalibratedFramesBanner(),

            Expanded(
              child: switch (_tab) {
                ImagingTab.liveView =>
                  _liveView(colors, selectedSection, narrow),
                ImagingTab.liveStack => _liveStack(colors, narrow),
                ImagingTab.sessionFrames => const ImagingSessionFrames(),
              },
            ),
          ],
        ),
      ),
    );
  }

  /// The Live stack tab: the stacked image on its own canvas, with the
  /// stacking controls beside it.
  ///
  /// The stack gets a canvas rather than a thumbnail because a region is
  /// marked ON it — the stacker registers every frame into the reference sub's
  /// pixel grid, so a box drawn here is a box in that sub's pixels, and a
  /// 180 px preview is not something anyone can mark a faint structure on.
  ///
  /// Narrow keeps the single scrolling column it has today, preview included:
  /// there is no room beside the controls for a canvas worth drawing on.
  Widget _liveStack(SkotiqColors colors, bool narrow) {
    if (narrow) return LiveStackNarrowWorkspace(colors: colors);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const Expanded(child: LiveStackCanvas()),
        LiveStackSidePanel(
          colors: colors,
          collapsed: _sidePanelCollapsed,
        ),
      ],
    );
  }

  /// The viewer tab: toolbar, edge-to-edge canvas with its glass HUD, and the
  /// controls — a side panel on the right when there is room, a bottom sheet
  /// under the canvas when there is not.
  ///
  /// "When there is not" is a question about HEIGHT as well as width. A phone
  /// held in landscape reports a tablet-ish width (932) and a very short height
  /// (430, less again with a keyboard up), and the 44 px section strip is 318
  /// px of buttons that cannot fold. The decision is made on this pane's OWN
  /// constraints so an embedded or remote layout reflows too.
  Widget _liveView(
    SkotiqColors colors,
    ImagingSection selectedSection,
    bool narrow,
  ) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final short = constraints.maxHeight.isFinite &&
            constraints.maxHeight < _shortViewportHeight;
        final tightWidth = constraints.maxWidth.isFinite &&
            constraints.maxWidth < _sidePanelMinWidth;
        return _liveViewFor(
          colors,
          selectedSection,
          narrow || short || tightWidth,
          short: short,
        );
      },
    );
  }

  /// Below this the side-panel strip cannot fit, so the controls become a
  /// sheet (matching the rule the pre-Observatory layout used).
  static const double _shortViewportHeight = 500;

  /// Below this pane width, opening a 330 px side panel beside the canvas
  /// leaves too little room for the starfield, viewer toolbar, and floating
  /// capture bar (for example a 768 dp portrait tablet beside its 64 dp rail).
  static const double _sidePanelMinWidth = 760;

  /// The widest the controls column gets beside the frame on a phone held
  /// on its side.
  static const double _landscapeSheetMaxWidth = 360;

  static bool _isLandscape(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width > size.height;
  }

  Widget _liveViewFor(
    SkotiqColors colors,
    ImagingSection selectedSection,
    bool narrow, {
    required bool short,
  }) {
    final viewer = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // Below the shell breakpoint there is no viewer toolbar at all
        // (`mockups/png/narrow.png`): the canvas starts under the status strip
        // and a tap on the frame opens the fullscreen viewer. Forty-four pixels
        // of overlay toggles on a 390 px phone is chrome competing with the
        // photons for a screen that has none to spare.
        if (!narrow)
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              // The shared shell can leave this pane shorter than the toolbar
              // while a route field owns the keyboard. In that state the
              // toolbar is not actionable; give its height to the canvas
              // instead of letting a fixed row overflow over the focused
              // controls pane.
              if (constraints.maxHeight < 96) return const SizedBox.shrink();
              ref.watch(imagingViewPrefsBinderProvider);
              return ImagingPreviewToolbar(
                showCrosshair:
                    ref.watch(imagingViewerStateProvider).showCrosshair,
                showStarOverlay:
                    ref.watch(imagingViewerStateProvider).showStarOverlay,
                isStoppingCapture: _isStoppingCapture,
                onZoomIn: _zoomIn,
                onZoomOut: _zoomOut,
                onFitToWindow: _fitToWindow,
                onZoom1to1: _zoom1to1,
                onAbortCapture: _abortCapture,
                onToggleCrosshair: _viewer.toggleCrosshair,
                onToggleStarOverlay: _viewer.toggleStarOverlay,
                onFullscreen: _openImmersive,
              );
            },
          ),
        // The one-time introduction, between the toolbar and the frame. It
        // takes no height once dismissed, and it is only offered while a
        // solved sub is up and no goal exists yet — see
        // `depthLockHintVisibleProvider`.
        if (!narrow)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              SkotiqTokens.spaceMd,
              SkotiqTokens.spaceSm,
              SkotiqTokens.spaceMd,
              0,
            ),
            child: DepthLockHint(
              onMarkRegion: () => ref
                  .read(depthLockRegionToolActiveProvider.notifier)
                  .state = true,
            ),
          ),
        Expanded(child: _canvas(colors, narrow)),
      ],
    );

    if (narrow) {
      final sideBySide = !_sidePanelCollapsed && short && _isLandscape(context);
      // Narrow: the canvas keeps the top of the screen and the controls become
      // a sheet with a horizontal section strip and two full-width buttons.
      final sheet = MeasuredBottomInsetReporter(
        onHeight: _setCaptureBarHeight,
        child: _ControlsSheet(
          colors: colors,
          selectedSection: selectedSection,
          onSectionSelected: _selectSection,
          isLooping: _isLooping,
          isSingleCapture: _isSingleCapture,
          isSavingCapture: _isSavingCapture,
          isStoppingCapture: _isStoppingCapture,
          onSnapshot: _takeSnapshot,
          onToggleLoop: _toggleLoop,
          showSections: !_sidePanelCollapsed,
          sideBySide: sideBySide,
        ),
      );
      // The header's panel button hides the sections: the frame takes the
      // height and the sheet keeps only Snapshot and Loop.
      if (_sidePanelCollapsed) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[Expanded(child: viewer), sheet],
        );
      }
      if (sideBySide) {
        // A phone on its side: the frame on the left at the full height,
        // the controls in a column beside it.
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: viewer),
            SizedBox(
              width: math.min(
                _landscapeSheetMaxWidth,
                MediaQuery.sizeOf(context).width * 0.42,
              ),
              child: sheet,
            ),
          ],
        );
      }
      // A tall phone gives the viewer the frame's own height at full width,
      // so no letterbox band is spent above and below it, but never so much
      // that the sheet loses its section strip, a form row and the capture
      // buttons; and never under 35% of the column.
      // Before the first frame there is nothing to show at frame size: the
      // viewer keeps its least share and the controls get the room.
      final aspect = ref.watch(
        currentImageProvider.select(
          (image) => image == null || image.height == 0
              ? null
              : image.width / image.height,
        ),
      );
      return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final height = constraints.maxHeight;
          final minSheet = height >= 600
              ? _ControlsSheet.minUsefulHeightTall
              : _ControlsSheet.minUsefulHeight;
          final roomLeft = height - minSheet;
          final viewerHeight = aspect == null
              ? height * 0.35
              : math.max(
                  height * 0.35,
                  math.min(constraints.maxWidth / aspect, roomLeft),
                );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SizedBox(height: viewerHeight, child: viewer),
              Expanded(child: sheet),
            ],
          );
        },
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(child: viewer),
        ImagingSidePanel(
          colors: colors,
          selectedSection: selectedSection,
          onSectionSelected: _selectSection,
          collapsed: _sidePanelCollapsed,
        ),
      ],
    );
  }

  /// The canvas and everything that floats over it.
  Widget _canvas(SkotiqColors colors, bool narrow) {
    final viewerState = ref.watch(imagingViewerStateProvider);
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: LivePreviewArea(
            key: TourTarget.imagingPreviewArea.key,
            colors: colors,
            zoomLevel: viewerState.zoomLevel,
            panOffset: viewerState.panOffset,
            showCrosshair: viewerState.showCrosshair,
            showStarOverlay: viewerState.showStarOverlay,
            isStoppingCapture: _isStoppingCapture,
            onZoomIn: _zoomIn,
            onZoomOut: _zoomOut,
            onPanUpdate: _panPreview,
            // Zero on narrow: this layout draws no capture bar, so nothing
            // competes with the histogram for the bottom-right corner.
            captureBarWidth: narrow ? 0 : ref.watch(captureBarWidthProvider),
          ),
        ),
        // The capture bar is glass over the frame, bottom-center (05 §14). On
        // narrow the sheet below carries Snapshot / Loop instead, so the bar
        // is not drawn twice.
        if (!narrow)
          Positioned(
            left: 0,
            right: 0,
            bottom: SkotiqTokens.spaceLg,
            child: Align(
              child: MeasuredBottomInsetReporter(
                onHeight: _setCaptureBarHeight,
                child: ImagingCaptureBar(
                  isLooping: _isLooping,
                  isSingleCapture: _isSingleCapture,
                  isSavingCapture: _isSavingCapture,
                  isStoppingCapture: _isStoppingCapture,
                  onSnapshot: _takeSnapshot,
                  onToggleLoop: _toggleLoop,
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// Opens the current frame in the fullscreen viewer — the screen's
  /// "Immersive" action. No frame, nothing to immerse in.
  void _openImmersive() {
    final image = ref.read(currentImageProvider);
    if (image == null) {
      context.showInfoSnackBar('Take a frame first, then view it full screen.');
      return;
    }
    FullscreenImageViewer.show(context, image);
  }
}

/// The narrow-layout controls sheet: a horizontal chip strip for the sections,
/// the selected section's body, and the two capture buttons full width.
class _ControlsSheet extends StatelessWidget {
  const _ControlsSheet({
    required this.colors,
    required this.selectedSection,
    required this.onSectionSelected,
    required this.isLooping,
    required this.isSingleCapture,
    required this.isSavingCapture,
    required this.isStoppingCapture,
    required this.onSnapshot,
    required this.onToggleLoop,
    this.showSections = true,
    this.sideBySide = false,
  });

  final SkotiqColors colors;
  final ImagingSection selectedSection;
  final ValueChanged<ImagingSection> onSectionSelected;
  final bool isLooping;
  final bool isSingleCapture;
  final bool isSavingCapture;
  final bool isStoppingCapture;
  final VoidCallback onSnapshot;
  final VoidCallback onToggleLoop;

  /// False while the header's panel button has the sections hidden: the sheet
  /// is then only the two capture buttons.
  final bool showSections;

  /// True when placed beside the canvas in a landscape Row rather than below
  /// it; switches the divider border from top to left.
  final bool sideBySide;

  /// The least a phone's sheet keeps: the section strip, one form row and
  /// the two capture buttons.
  static const double minUsefulHeight = 220;

  /// On taller screens (foldables, portrait tablets), keep enough room for the
  /// section strip, three form rows, and the capture bar so controls aren't
  /// clipped behind the shutter row.
  static const double minUsefulHeightTall = 290;

  /// Below this the section chip strip stands down: 40 px of navigation in a
  /// sheet this short is 40 px the field being typed into does not have.
  static const double _stripFloor = 140;

  /// Below this even the two capture buttons stand down. The only thing that
  /// squeezes a sheet this far is a keyboard, and an operator with a keyboard
  /// up is typing a number, not firing the shutter; both come back the moment
  /// it closes.
  static const double _buttonsFloor = 96;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        border: sideBySide
            ? Border(left: BorderSide(color: colors.border))
            : Border(top: BorderSide(color: colors.border)),
      ),
      child: SafeArea(
        top: false,
        left: !sideBySide,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final height = constraints.maxHeight;
            final showStrip =
                showSections && (!height.isFinite || height >= _stripFloor);
            final showButtons = !height.isFinite || height >= _buttonsFloor;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (showStrip)
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(
                      SkotiqTokens.spaceLg,
                      SkotiqTokens.spaceSm,
                      SkotiqTokens.spaceLg,
                      0,
                    ),
                    child: Row(
                      children: <Widget>[
                        for (final section in ImagingSection.values)
                          Padding(
                            padding: const EdgeInsets.only(
                              right: SkotiqTokens.spaceXs,
                            ),
                            child: SkotiqChip(
                              key: section.strip.buttonKey,
                              label:
                                  section.strip.label ?? section.strip.tooltip,
                              icon: section.strip.icon,
                              selected: section == selectedSection,
                              onTap: () => onSectionSelected(section),
                            ),
                          ),
                      ],
                    ),
                  ),
                // The section body takes whatever the sheet has left after the
                // chip strip and the two buttons — never a fraction of the
                // WINDOW, which is a different number the moment a keyboard is
                // up. Each section scrolls internally, so this can shrink to
                // nothing without overflowing.
                if (showSections)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: SkotiqTokens.spaceLg,
                        vertical: SkotiqTokens.spaceSm,
                      ),
                      child: ImagingSectionBody(
                        colors: colors,
                        section: selectedSection,
                      ),
                    ),
                  ),
                if (showButtons)
                  // A running plan owns the camera: Snapshot only says "Run
                  // capturing", and Tonight's manual actions pause the run
                  // first. The panels get the room instead; a paused run
                  // gives the buttons back.
                  Consumer(
                    builder: (context, ref, buttons) => ref.watch(
                      // Running only: a paused run leaves the camera free.
                      sequenceExecutionStateProvider.select(
                        (s) => s.isBusy && s != SequenceExecutionState.paused,
                      ),
                    )
                        ? const SizedBox.shrink()
                        : buttons!,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: showSections
                            ? Border(
                                top: BorderSide(color: colors.border),
                              )
                            : null,
                      ),
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          SkotiqTokens.spaceLg,
                          showSections
                              ? SkotiqTokens.spaceSm
                              : SkotiqTokens.spaceMd,
                          SkotiqTokens.spaceLg,
                          SkotiqTokens.spaceMd,
                        ),
                        child: _SheetCaptureButtons(
                          isLooping: isLooping,
                          isSingleCapture: isSingleCapture,
                          isSavingCapture: isSavingCapture,
                          isStoppingCapture: isStoppingCapture,
                          onSnapshot: onSnapshot,
                          onToggleLoop: onToggleLoop,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The sheet's Loop and Snapshot buttons; Snapshot is the page's single
/// primary in this layout.
///
/// The two share the row in halves. When Snapshot's label needs more than a
/// half ("Snapshot (host)" on a 360 dp phone), Snapshot takes the width its
/// label needs and Loop the rest, as long as Loop's own label still fits.
/// Where even that cuts a label (the side pane of a phone on its side), both
/// drop their icons before either word is cut.
class _SheetCaptureButtons extends ConsumerWidget {
  const _SheetCaptureButtons({
    required this.isLooping,
    required this.isSingleCapture,
    required this.isSavingCapture,
    required this.isStoppingCapture,
    required this.onSnapshot,
    required this.onToggleLoop,
  });

  final bool isLooping;
  final bool isSingleCapture;
  final bool isSavingCapture;
  final bool isStoppingCapture;
  final VoidCallback onSnapshot;
  final VoidCallback onToggleLoop;

  static const double _gap = SkotiqTokens.spaceSm;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connected = ref.watch(cameraStateProvider).connectionState ==
        DeviceConnectionState.connected;
    final hint = connected ? null : 'Connect a camera in Equipment first';
    final snapshot = snapshotButtonFace(
      connected: connected,
      isLooping: isLooping,
      isSingleCapture: isSingleCapture,
      isSavingCapture: isSavingCapture,
      isStoppingCapture: isStoppingCapture,
      runIsExposing: ref.watch(runIsExposingProvider),
      hostSuffix: ref.watch(captureHostSuffixProvider),
    );
    final loop = loopButtonFace(
      connected: connected,
      isLooping: isLooping,
      isSingleCapture: isSingleCapture,
      isStoppingCapture: isStoppingCapture,
    );
    SkotiqButton loopButton({required bool withIcon}) => SkotiqButton(
          key: TourTarget.imagingLoopButton.key,
          label: loop.label,
          icon: withIcon ? loop.icon : null,
          size: ButtonSize.large,
          variant: loop.variant,
          semanticsHint: hint,
          onPressed: loop.enabled ? onToggleLoop : null,
        );
    SkotiqButton snapshotButton({required bool withIcon}) => SkotiqButton(
          key: TourTarget.imagingSnapshotButton.key,
          label: snapshot.label,
          icon: withIcon ? snapshot.icon : null,
          size: ButtonSize.large,
          variant: snapshot.variant,
          isLoading: snapshot.loading,
          semanticsHint: hint,
          onPressed: snapshot.enabled ? onSnapshot : null,
        );
    return LayoutBuilder(
      builder: (context, constraints) {
        final half = (constraints.maxWidth - _gap) / 2;
        double needs(String label, {bool hasIcon = true}) =>
            SkotiqButton.measureWidth(
              context,
              label: label,
              hasIcon: hasIcon,
              size: ButtonSize.large,
            ).ceilToDouble();
        bool fits({required bool icons}) =>
            needs(snapshot.label, hasIcon: icons) +
                _gap +
                needs(loop.label, hasIcon: icons) <=
            constraints.maxWidth;
        final withIcons = fits(icons: true) || !fits(icons: false);
        final snapshotNeeds = needs(snapshot.label, hasIcon: withIcons);
        final halves = snapshotNeeds <= half || !fits(icons: withIcons);
        return Row(
          children: <Widget>[
            Expanded(child: loopButton(withIcon: withIcons)),
            const SizedBox(width: _gap),
            if (halves)
              Expanded(child: snapshotButton(withIcon: withIcons))
            else
              SizedBox(
                width: snapshotNeeds,
                child: snapshotButton(withIcon: withIcons),
              ),
          ],
        );
      },
    );
  }
}
