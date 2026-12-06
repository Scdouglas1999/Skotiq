part of '../weather_screen.dart';

/// The page header: `cloud-sun` · "Weather" · safety chip · refresh · settings.
///
/// The chip rides in [PageHeader.actions] rather than beside the title because
/// `PageHeader` takes only a `String context` there; see notes.md deviation 1.
class _WeatherHeader extends StatelessWidget {
  final WeatherSafetyStatus status;
  final bool monitoring;
  final SafetySourceReading monitor;

  /// Safe only because the fail mode passes missing data.
  final bool noData;
  final VoidCallback onRefresh;
  final VoidCallback onSettingsTap;
  final bool isLoading;

  const _WeatherHeader({
    required this.status,
    required this.monitoring,
    required this.monitor,
    this.noData = false,
    required this.onRefresh,
    required this.onSettingsTap,
    required this.isLoading,
  });

  @override
  Widget build(BuildContext context) {
    final label = weatherSafetyChipLabel(
      status: status,
      monitoring: monitoring,
      monitor: monitor,
      noData: noData,
    );
    // A small phone's header cannot hold the title, the chip's words and
    // both buttons: there the chip is its colored dot, and says its words
    // on a long press and to a screen reader.
    final dotOnly =
        MediaQuery.sizeOf(context).width < SkotiqTokens.smallPhoneWidth;
    final Widget chip = SkotiqChip(
      label: dotOnly ? '' : label,
      tone: weatherSafetyChipTone(
        status: status,
        monitoring: monitoring,
        monitor: monitor,
        noData: noData,
      ),
      dot: true,
    );
    final shownChip = dotOnly
        ? Tooltip(
            message: label,
            child: Semantics(label: label, child: chip),
          )
        : chip;
    // Flexible only where the chip can run out of room: "Not monitored" plus
    // two 32 px buttons plus the title does not fit 360 px, and a header that
    // overflows is worse than a label that shortens. On a wide header a
    // Flexible chip splits the free space with the title's Expanded, so the
    // chip and both buttons sat mid-header instead of at its right edge.
    final narrow = ShellLayout.of(context).narrowWindow;
    return SafeArea(
      bottom: false,
      child: PageHeader(
        icon: SkotiqIcons.weather,
        title: 'Weather',
        actions: [
          if (narrow && !dotOnly) Flexible(child: shownChip) else shownChip,
          SkotiqIconButton(
            key: TourTarget.weatherRefreshButton.key,
            icon: SkotiqIcons.refresh,
            tooltip: 'Refresh radar data',
            onPressed: isLoading ? null : onRefresh,
          ),
          SkotiqIconButton(
            icon: SkotiqIcons.settings,
            tooltip: 'Weather settings',
            onPressed: onSettingsTap,
          ),
        ],
      ),
    );
  }
}

/// The screen's ONE banner slot.
///
/// A stale fetch outranks a stranded auto-park policy: the first means the
/// numbers on screen may be wrong, the second means a policy will not fire.
/// Everything else the screen has to say about safety is said by the header
/// chip and the conditions HUD, so it never becomes a second banner.
class _WeatherBanner extends StatelessWidget {
  final bool showFetchFailure;
  final bool autoParkStranded;
  final VoidCallback onRetry;
  final VoidCallback onOpenSettings;

  const _WeatherBanner({
    required this.showFetchFailure,
    required this.autoParkStranded,
    required this.onRetry,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    if (!showFetchFailure && !autoParkStranded) {
      return const SizedBox.shrink();
    }

    final banner = showFetchFailure
        ? SkotiqBanner(
            title: 'Weather data unavailable',
            message: 'Conditions may be out of date. Check your connection.',
            tone: BannerTone.error,
            action: SkotiqButton(
              label: 'Retry',
              variant: ButtonVariant.secondary,
              size: ButtonSize.small,
              onPressed: onRetry,
            ),
          )
        : SkotiqBanner(
            title: 'Auto-park will not fire',
            message: 'It also needs "Park on unsafe weather" in Automation '
                '& safety, which is off.',
            tone: BannerTone.warning,
            action: SkotiqButton(
              label: 'Open settings',
              variant: ButtonVariant.secondary,
              size: ButtonSize.small,
              onPressed: onOpenSettings,
            ),
          );

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SkotiqTokens.space2xl,
        SkotiqTokens.spaceMd,
        SkotiqTokens.space2xl,
        0,
      ),
      child: banner,
    );
  }
}

/// The radar control bar that floats over the bottom of the map.
///
/// One glass element carrying everything the loop needs: the satellite legend
/// (wide only), the transport and scrub track, the frame's time, the playback
/// speed, and a toggle that reveals the opacity and contrast sliders in place
/// rather than opening a fifth glass panel.
class _RadarControlBar extends StatelessWidget {
  /// Wide enough for the legend and one row of controls. Below it the legend
  /// goes and the readouts move under the transport.
  final bool wide;
  final List<RadarFrame> frames;
  final int currentIndex;
  final ValueChanged<int> onFrameChanged;
  final bool isPlaying;
  final VoidCallback onPlayPauseToggle;
  final double playbackSpeed;
  final ValueChanged<double> onSpeedChanged;
  final double opacity;
  final double contrast;
  final ValueChanged<double> onOpacityChanged;
  final ValueChanged<double> onContrastChanged;
  final bool displayControlsOpen;
  final VoidCallback onDisplayControlsToggle;

  const _RadarControlBar({
    required this.wide,
    required this.frames,
    required this.currentIndex,
    required this.onFrameChanged,
    required this.isPlaying,
    required this.onPlayPauseToggle,
    required this.playbackSpeed,
    required this.onSpeedChanged,
    required this.opacity,
    required this.contrast,
    required this.onOpacityChanged,
    required this.onContrastChanged,
    required this.displayControlsOpen,
    required this.onDisplayControlsToggle,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (wide) ...[
              const SatelliteLegend(compact: true),
              const SizedBox(width: SkotiqTokens.spaceLg),
            ],
            Expanded(
              child: RadarTimelineScrubber(
                key: TourTarget.weatherTimeline.key,
                frames: frames,
                currentIndex: currentIndex,
                onFrameChanged: onFrameChanged,
                isPlaying: isPlaying,
                onPlayPauseToggle: onPlayPauseToggle,
                playbackSpeed: playbackSpeed,
                onSpeedChanged: onSpeedChanged,
                stacked: !wide,
              ),
            ),
            const SizedBox(width: SkotiqTokens.spaceSm),
            SkotiqIconButton(
              icon: SkotiqIcons.sliders,
              tooltip: 'Radar display',
              size: IconButtonSize.sm,
              selected: displayControlsOpen,
              onPressed: onDisplayControlsToggle,
            ),
          ],
        ),
        if (displayControlsOpen) ...[
          const SizedBox(height: SkotiqTokens.spaceSm),
          _RadarSliderRow(
            icon: SkotiqIcons.layers,
            label: 'Opacity',
            value: opacity,
            min: 0.0,
            max: 1.0,
            displayValue: '${(opacity * 100).toInt()}%',
            onChanged: onOpacityChanged,
          ),
          const SizedBox(height: SkotiqTokens.spaceXs),
          _RadarSliderRow(
            icon: LucideIcons.contrast,
            label: 'Contrast',
            value: contrast,
            min: 0.0,
            max: 2.5,
            displayValue: _contrastLabel(contrast),
            onChanged: onContrastChanged,
          ),
        ],
      ],
    );
  }

  static String _contrastLabel(double value) {
    if (value <= 0.2) return 'Off';
    if (value <= 0.8) return 'Low';
    if (value <= 1.3) return 'Medium';
    if (value <= 1.8) return 'High';
    return 'Max';
  }
}

/// One labeled slider inside the control bar.
///
/// The label sits to the LEFT in a [FormRow] (05 §8), not above the control,
/// and the value reads out on the right so the slider itself keeps the width.
class _RadarSliderRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final double value;
  final double min;
  final double max;
  final String displayValue;
  final ValueChanged<double> onChanged;

  const _RadarSliderRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.displayValue,
    required this.onChanged,
  });

  /// Wide enough for "Medium" and "100%" at `readoutSm`.
  static const double _valueWidth = 56;

  /// The icon plus its gap, taken out of the `FormRow` label column so the
  /// slider tracks line up with each other.
  static const double _labelWidth =
      FormRow.defaultLabelWidth - SkotiqTokens.iconSm - SkotiqTokens.spaceSm;

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return Row(
      children: [
        Icon(icon, size: SkotiqTokens.iconSm, color: colors.textMuted),
        const SizedBox(width: SkotiqTokens.spaceSm),
        Expanded(
          child: FormRow(
            label: label,
            labelWidth: _labelWidth,
            child: Row(
              children: [
                Expanded(
                  child: SkotiqSlider(
                    value: value,
                    min: min,
                    max: max,
                    onChanged: onChanged,
                  ),
                ),
                const SizedBox(width: SkotiqTokens.spaceSm),
                SizedBox(
                  width: _valueWidth,
                  child: Text(
                    displayValue,
                    textAlign: TextAlign.end,
                    style: SkotiqTypography.readoutSm.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _WeatherLoadingBody extends StatelessWidget {
  const _WeatherLoadingBody();

  @override
  Widget build(BuildContext context) {
    return const Center(
        child: SkotiqMark(motion: SkotiqMarkMotion.loading, size: 36));
  }
}

/// No observing site: the radar is the only thing that needs one.
class _NoLocationBody extends StatelessWidget {
  const _NoLocationBody();

  @override
  Widget build(BuildContext context) {
    return _WeatherEmptyBody(
      icon: SkotiqIcons.location,
      title: 'No observing site',
      body: 'Radar needs to know where you are before it can show the sky '
          'above you.',
      action: SkotiqButton(
        label: 'Set your location',
        variant: ButtonVariant.secondary,
        size: ButtonSize.small,
        onPressed: () => openSettings(context, SettingsSectionId.location),
      ),
    );
  }
}

/// A site is set, but no radar frame and no forecast came back.
class _NoSourceBody extends StatelessWidget {
  final VoidCallback onRetry;

  const _NoSourceBody({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return _WeatherEmptyBody(
      icon: SkotiqIcons.cloud,
      title: 'No weather source',
      body: 'No radar, satellite or forecast service answered for your site. '
          'Check this computer\'s internet connection.',
      action: SkotiqButton(
        label: 'Retry',
        icon: SkotiqIcons.refresh,
        variant: ButtonVariant.secondary,
        size: ButtonSize.small,
        onPressed: onRetry,
      ),
    );
  }
}

/// An empty state in place of the map, with what still applies beneath it.
///
/// A connected weather station or safety monitor reports without a site or a
/// network, so its readings follow when one is connected. The safety policy is
/// settings, not readings: it shows either way, with what it does while no
/// data arrives, since a fail-closed rule can still park the mount here.
class _WeatherEmptyBody extends ConsumerWidget {
  final IconData icon;
  final String title;
  final String body;
  final Widget action;

  const _WeatherEmptyBody({
    required this.icon,
    required this.title,
    required this.body,
    required this.action,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = SkotiqColors.of(context);
    final hasSensors = ref.watch(weatherStateProvider).connectionState ==
            DeviceConnectionState.connected ||
        ref.watch(safetyMonitorStateProvider).connectionState ==
            DeviceConnectionState.connected;
    final compact = ShellLayout.of(context).narrowWindow;

    return SingleChildScrollView(
      padding: compact
          ? SkotiqTokens.screenPaddingCompact
          : SkotiqTokens.screenPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DecoratedBox(
            decoration: SkotiqDecorations.well(colors),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                vertical: SkotiqTokens.space3xl,
              ),
              child: Center(
                child: EmptyState(
                  icon: icon,
                  title: title,
                  body: body,
                  action: action,
                ),
              ),
            ),
          ),
          const SizedBox(height: SkotiqTokens.spaceLg),
          SkotiqPanel(
            head: PanelHead(
              icon: hasSensors ? SkotiqIcons.weather : SkotiqIcons.shieldOk,
              label: hasSensors ? 'Conditions' : 'Weather safety',
              trailing: [
                SkotiqButton(
                  label: 'Change',
                  variant: ButtonVariant.ghost,
                  size: ButtonSize.small,
                  onPressed: () =>
                      openSettings(context, SettingsSectionId.weatherSafety),
                ),
              ],
            ),
            child: hasSensors
                ? const _WeatherConditions(
                    alert: null,
                    motion: null,
                    lastUpdate: null,
                    cloudCoverPercent: null,
                    alertRadiusKm: null,
                    expanded: true,
                  )
                : const _SafetyPolicy(noData: true),
          ),
        ],
      ),
    );
  }
}

/// The settings store could not be read, so no verdict can be trusted.
class _SettingsUnavailableBody extends StatelessWidget {
  final VoidCallback onRetry;

  const _SettingsUnavailableBody({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: EmptyState(
        icon: SkotiqIcons.warning,
        title: 'Weather settings unavailable',
        body: 'The observing location and weather configuration could not be '
            'loaded, so conditions are unknown.',
        action: SkotiqButton(
          label: 'Retry',
          icon: SkotiqIcons.refresh,
          variant: ButtonVariant.secondary,
          size: ButtonSize.small,
          onPressed: onRetry,
        ),
      ),
    );
  }
}
