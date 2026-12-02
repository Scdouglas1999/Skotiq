part of '../polar_alignment_screen.dart';

/// Width at which the run strip sets the activity beside the step rail.
const double _runStripRowMinWidth = 640;

extension _CenterPanel on _PolarAlignmentScreenState {
  /// The idle guide: the first unmet prerequisite, then the setup checklist.
  ///
  /// It heads the settings column rather than filling a center column of its
  /// own.
  Widget _buildIdleGuide(SkotiqColors colors) {
    final first = _startBlockers().firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // One banner, for the prerequisite to fix first (05 §11). The header
        // primary's tooltip lists them all; fixing this one brings up the next.
        if (first != null) ...[
          KeyedSubtree(
            key: startBlockedNoticeKey,
            child: _startBlockerBanner(first),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
        ],
        _buildSetupInstructions(colors),
      ],
    );
  }

  Widget _startBlockerBanner(_StartBlocker blocker) {
    switch (blocker.kind) {
      case _StartBlockerKind.solver:
        return const PlateSolverRequiredBanner(
          contextMessage: 'Polar alignment plate-solves each capture to '
              'measure mount error.',
        );
      case _StartBlockerKind.site:
        return SkotiqBanner(
          tone: BannerTone.warning,
          title: 'No observing location set.',
          message: 'Polar error is measured relative to your site latitude.',
          action: SkotiqButton(
            label: 'Set a location',
            variant: ButtonVariant.secondary,
            size: ButtonSize.small,
            onPressed: () => openSettings(context, SettingsSectionId.location),
          ),
        );
      case _StartBlockerKind.rig:
        return SkotiqBanner(
          tone: BannerTone.warning,
          title: 'Cannot start yet.',
          message: blocker.reason,
          action: SkotiqButton(
            label: 'Open Equipment',
            variant: ButtonVariant.secondary,
            size: ButtonSize.small,
            onPressed: () => context.go(AppRoute.equipment.path),
          ),
        );
      case _StartBlockerKind.parked:
      case _StartBlockerKind.checking:
        return SkotiqBanner(
          tone: blocker.kind == _StartBlockerKind.parked
              ? BannerTone.warning
              : BannerTone.info,
          title: 'Cannot start yet.',
          message: blocker.reason,
        );
    }
  }

  /// The finished run's summary, complete or failed. A run in progress has
  /// its own body (see [_buildLiveBody]).
  Widget _buildCenterPanel(
    SkotiqColors colors,
    PolarAlignmentState state,
    PolarAlignmentConfig config,
  ) {
    return Container(
      color: colors.background,
      child: state.phase == PolarAlignPhase.complete
          ? _cappedScroll(_buildCompleteStatus(colors, state))
          : _cappedScroll(_buildErrorStatus(colors, state)),
    );
  }

  /// A scrolling, width-capped column for the terminal summaries, so their
  /// copy never runs the full width of a wide center column nor wraps one
  /// word per line in a narrow one.
  Widget _cappedScroll(Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceLg),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 2 * SkotiqTokens.spaceLg)
                  .clamp(0.0, double.infinity),
            ),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth:
                      constraints.maxWidth < 480 ? constraints.maxWidth : 560,
                ),
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }

  /// The operator has turned the mount by hand: the run measures the next
  /// point now.
  Future<void> _rotationDone() async {
    try {
      await ref.read(imagingBackendProvider).polarAlignmentRotationDone();
    } catch (e) {
      if (mounted) context.showErrorSnackBar('Could not reach the run: $e');
    }
  }

  /// The strip over the live frame: the four steps of the run as a compact
  /// rail, and what the rig is doing now beside it (under it on a narrow
  /// column).
  Widget _buildRunStrip(SkotiqColors colors, PolarAlignmentState state) {
    final point = state.currentPoint;
    final phase = state.phase;
    final measuring = phase == PolarAlignPhase.measuring;
    final adjusting = phase == PolarAlignPhase.adjusting;

    final rail = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ProgressStep(
          colors: colors,
          number: 1,
          label: 'Point 1',
          isActive: measuring && point <= 1,
          isComplete: point > 1 || adjusting,
        ),
        _ProgressConnector(colors: colors, isComplete: point > 1 || adjusting),
        _ProgressStep(
          colors: colors,
          number: 2,
          label: 'Point 2',
          isActive: measuring && point == 2,
          isComplete: point > 2 || adjusting,
        ),
        _ProgressConnector(colors: colors, isComplete: point > 2 || adjusting),
        _ProgressStep(
          colors: colors,
          number: 3,
          label: 'Point 3',
          isActive: measuring && point == 3,
          isComplete: adjusting,
        ),
        _ProgressConnector(colors: colors, isComplete: adjusting),
        _ProgressStep(
          colors: colors,
          number: 4,
          label: 'Adjust',
          isActive: adjusting,
          isComplete: phase == PolarAlignPhase.complete,
        ),
      ],
    );
    final activity = PolarRunActivityLine(
      state: state,
      onRotationDone: _rotationDone,
    );

    return Container(
      key: TourTarget.polarProgress.key,
      padding: const EdgeInsets.symmetric(
        vertical: SkotiqTokens.spaceSm,
        horizontal: SkotiqTokens.spaceLg,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceAlt,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= _runStripRowMinWidth) {
            return Row(
              children: [
                rail,
                const SizedBox(width: SkotiqTokens.spaceLg),
                Container(width: 1, height: 28, color: colors.border),
                const SizedBox(width: SkotiqTokens.spaceLg),
                Expanded(child: activity),
              ],
            );
          }
          // A narrow column: the rail scrolls rather than overflow, and the
          // activity takes the full width under it.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                child: rail,
              ),
              const SizedBox(height: SkotiqTokens.spaceSm),
              activity,
            ],
          );
        },
      ),
    );
  }

  /// What this method does, and the four things the operator has to do
  /// before starting — at the head of the settings column.
  ///
  /// The steps the app can check are marked done when they are: a "Connect
  /// the camera and the mount" step still open beside two green chips told
  /// the operator to do something already done. The pointing steps cannot be
  /// verified from here, so they stay open rather than claim otherwise.
  Widget _buildSetupInstructions(SkotiqColors colors) {
    final isAllSky = ref.watch(polarAlignmentUiStateProvider).mode ==
        PolarAlignmentMode.allSky;
    final cameraConnected = ref.watch(cameraStateProvider
        .select((s) => s.connectionState == DeviceConnectionState.connected));
    final mountConnected = ref.watch(mountStateProvider
        .select((s) => s.connectionState == DeviceConnectionState.connected));
    final connected = cameraConnected && mountConnected;
    final connectStep = ChecklistStep(
      title: 'Connect the camera and the mount',
      state: connected ? ChecklistStepState.done : ChecklistStepState.todo,
    );

    final steps = isAllSky
        ? <ChecklistStep>[
            const ChecklistStep(
              title: 'Point at any bright star field',
              detail: 'It does not have to be near the pole.',
            ),
            connectStep,
            const ChecklistStep(title: 'Set the exposure below, then start'),
            const ChecklistStep(
              title: 'Follow the live reticle while you adjust',
              detail: 'Azimuth and altitude error, live.',
            ),
          ]
        : <ChecklistStep>[
            const ChecklistStep(
              title: 'Roughly align the mount to the pole',
              detail: 'Within a few degrees is enough.',
            ),
            const ChecklistStep(
              title: 'Point the telescope near the celestial pole',
            ),
            connectStep,
            const ChecklistStep(
              title: 'Set the options below, then start',
              detail: 'The bullseye then tracks the error while you adjust.',
            ),
          ];

    return SkotiqPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SectionTitle(
            icon: isAllSky ? SkotiqIcons.globe : SkotiqIcons.compass,
            title: isAllSky
                ? 'All-sky polar alignment'
                : 'Three-point polar alignment',
          ),
          Text(
            isAllSky
                ? 'Align from any part of the sky. Skotiq plate-solves '
                    'a live frame and shows the azimuth and altitude error '
                    'while you adjust the mount.'
                : 'Skotiq captures three images at different positions, '
                    'plate-solves each one, and works out how far the '
                    "mount's polar axis is from the pole.",
            style:
                SkotiqTypography.bodySm.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          Checklist(steps: steps),
        ],
      ),
    );
  }
}
