part of '../connected_device_card.dart';

extension _ConnectedDeviceStatusAndDisplay on _ConnectedDeviceCardState {
  DeviceSlotState<Object?> get _slot => ref.watch(widget.type.slot.state);

  DeviceConnectionState _getConnectionState() => _slot.connectionState;

  Widget _buildHeader(
      SkotiqColors colors, Color accentColor, DeviceConnectionState state) {
    final deviceName = _getDeviceName();

    return Row(
      children: [
        // 32 px icon square in a well — tone, not a tinted accent chip.
        Container(
          width: _deviceIconSquare,
          height: _deviceIconSquare,
          decoration: SkotiqDecorations.well(colors),
          child: Icon(
            widget.type.icon,
            size: _deviceIconSize,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(width: SkotiqTokens.spaceSm + 2),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.type.displayName.toUpperCase(),
                style: SkotiqTypography.eyebrow.copyWith(
                  color: colors.textMuted,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              // A name a couple of characters over the column width must
              // shrink to fit before any of it is dropped: at 1600x900 the
              // FILTER WHEEL card ellipsised to "Simulated Filter ..." beside
              // camera, mount and focuser cards of the same width showing
              // their full names, so one card looked like it held a different,
              // mangled device. The ellipsis (and a tooltip) stays for a name
              // that is genuinely too long.
              Tooltip(
                message: deviceName,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    deviceName,
                    maxLines: 1,
                    style: SkotiqTypography.bodyStrong.copyWith(
                      color: colors.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (widget.detail case final detail?)
                Text(
                  detail,
                  style: SkotiqTypography.caption.copyWith(
                    color: colors.textMuted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
        const SizedBox(width: SkotiqTokens.spaceSm),
        if (state == DeviceConnectionState.connected)
          _buildUnverifiedMarker(colors),
        _buildConnectionBadge(state, colors),
      ],
    );
  }

  /// A warning mark beside the status chip when the read-only connect check
  /// could not verify part of what this device reports; hover or tap for
  /// which fields.
  Widget _buildUnverifiedMarker(SkotiqColors colors) {
    final deviceId = _slot.deviceId;
    final fields = deviceId == null
        ? null
        : ref.watch(unverifiedDeviceFieldsProvider)[deviceId];
    if (fields == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(right: SkotiqTokens.spaceXs),
      child: Tooltip(
        message: unverifiedDeviceText(widget.type.noun, fields),
        triggerMode: TooltipTriggerMode.tap,
        constraints: const BoxConstraints(maxWidth: 360),
        child: Semantics(
          label: 'Not verified at connect',
          child: Icon(
            LucideIcons.alertTriangle,
            size: 16,
            color: colors.warning,
          ),
        ),
      ),
    );
  }

  /// Full-width notice for a device that is connected but is NOT the device the
  /// active profile assigns to this slot.
  ///
  /// Returns [SizedBox.shrink] otherwise, so a profile device keeps its compact
  /// card.
  Widget _buildSessionOnlyNotice(
    SkotiqColors colors,
    DeviceConnectionState state,
  ) {
    if (state != DeviceConnectionState.connected || !widget.sessionOnly) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: SkotiqTokens.spaceSm),
      child: _SessionOnlyNotice(
        colors: colors,
        onAddToProfile: _addToProfile,
      ),
    );
  }

  /// When the device is in an error state, render a full-width
  /// row beneath the header that surfaces the same plain-language headline the
  /// troubleshooter dialog uses (via [DeviceErrorSubtitle]), with the raw driver
  /// message carried verbatim in the tooltip and a Diagnose button that opens
  /// the full [ConnectionTroubleshooterDialog]. Returns
  /// [SizedBox.shrink] when the device is healthy so the card keeps its compact
  /// layout. Placed as its own full-width row (not inside the header's narrow
  /// name column) so the headline and the Diagnose affordance have room to sit
  /// side by side without crowding the connection badge.
  Widget _buildErrorSubtitle(SkotiqColors colors, DeviceConnectionState state) {
    if (state != DeviceConnectionState.error) {
      return const SizedBox.shrink();
    }
    final errorMessage = _getDeviceError()?.message;
    if (errorMessage == null || errorMessage.isEmpty) {
      return const SizedBox.shrink();
    }
    final driverType =
        driverTypeFromDeviceId(_slot.retryDeviceId) ?? DriverType.native;
    return Padding(
      padding: const EdgeInsets.only(top: SkotiqTokens.spaceSm),
      child: DeviceErrorSubtitle(
        descriptiveSubtitle: '',
        isError: true,
        errorMessage: errorMessage,
        deviceType: widget.type,
        driverType: driverType,
        colors: colors,
        onDiagnose: () => _openTroubleshooter(
          driverType: driverType,
          rawError: errorMessage,
        ),
      ),
    );
  }

  /// Opens the guided [ConnectionTroubleshooterDialog] for this device,
  /// classifying the failure with the same knowledge base that powers the
  /// inline [DeviceErrorSubtitle] headline. The raw driver string is carried
  /// through verbatim (errors-are-a-feature). Its "Retry connection" is the
  /// card's Retry.
  Future<void> _openTroubleshooter({
    required DriverType driverType,
    required String rawError,
  }) async {
    final retry = await showConnectFailureHelp(
      context,
      deviceType: widget.type,
      driverType: driverType,
      failure: rawError,
    );
    if (retry && mounted) await _retryConnect();
  }

  DeviceError? _getDeviceError() => _slot.lastError;

  /// Resolve the device's display name, preferring the live discovery model
  /// name (e.g. "ZWO ASI1600MM-Cool"). Watching discovery here means the card
  /// updates reactively once a slow native SDK enumeration populates the
  /// discovery cache — even when the device connected (and its state name was
  /// set to the raw id) before that enumeration finished. Falls back to the
  /// connected state name, then the formatted id via [_getDeviceDisplayName].
  String _resolveDisplayName(
      String? stateName, String? deviceId, String fallback) {
    if (deviceId != null && deviceId.isNotEmpty) {
      final discovered = ref.watch(unifiedDiscoveryProvider).rawDevices;
      for (final device in discovered) {
        if (device.id == deviceId &&
            device.name.isNotEmpty &&
            device.name != deviceId) {
          return device.name;
        }
      }
    }
    return _getDeviceDisplayName(stateName, deviceId, fallback);
  }

  String _getDeviceName() {
    final slot = _slot;
    return _resolveDisplayName(
      slot.deviceName,
      slot.deviceId,
      widget.type.displayName,
    );
  }

  Widget _buildConnectionBadge(
      DeviceConnectionState state, SkotiqColors colors) {
    // A device connected outside the profile is reported as "Session only" so
    // the chip and the note beneath it say the same thing once.
    if (state == DeviceConnectionState.connected && widget.sessionOnly) {
      return const SkotiqChip(
        label: 'Session only',
        tone: ChipTone.warning,
        dot: true,
      );
    }
    final (tone, text) = switch (state) {
      DeviceConnectionState.connected => (ChipTone.success, 'Connected'),
      DeviceConnectionState.connecting => (ChipTone.warning, 'Connecting'),
      DeviceConnectionState.error => (ChipTone.error, 'Error'),
      DeviceConnectionState.disconnected => (ChipTone.neutral, 'Not connected'),
    };
    return SkotiqChip(label: text, tone: tone, dot: true);
  }

  Widget _buildMetricsRow(SkotiqColors colors) {
    final metrics = _getMetrics();
    if (metrics.isEmpty) return const SizedBox.shrink();

    // A readout NEVER ellipsises: an "00:00:…" or "+47° 1…" is not a smaller
    // reading, it is a different one. When the widest value cannot fit the
    // panel at 20 px, the whole row steps down to 14 px together (so the row
    // still reads as one scale) and the gap tightens with it.
    //
    // The width comes from [DeviceTileWidth], NOT a LayoutBuilder: the grid
    // lays its rows out inside an IntrinsicHeight, and a LayoutBuilder has no
    // intrinsic height — which collapsed the panel to its header and painted
    // the actions outside it.
    final available = DeviceTileWidth.of(context) -
        SkotiqTokens.spaceLg * 2 -
        _deviceReadoutGap * (metrics.length - 1);
    final widest = metrics.fold<double>(
      0,
      (best, metric) {
        final width = _readoutWidth(metric, ReadoutSize.md);
        return width > best ? width : best;
      },
    );
    final fits = widest * metrics.length <= available;

    return ReadoutRow(
      gap: fits ? _deviceReadoutGap : _deviceReadoutGapDense,
      children: [
        for (final metric in metrics)
          Readout(
            value: metric.value,
            unit: metric.unit,
            label: metric.label,
            size: fits ? ReadoutSize.md : ReadoutSize.sm,
            valueColor: metric.valueColor,
          ),
      ],
    );
  }

  /// Width [metric] needs at [size], measured with the real style rather than
  /// guessed from the character count (the mono face is not the UI face, and
  /// the label can be wider than the value).
  double _readoutWidth(_DeviceMetric metric, ReadoutSize size) {
    final valueStyle = switch (size) {
      ReadoutSize.lg => SkotiqTypography.readoutLg,
      ReadoutSize.md => SkotiqTypography.readoutMd,
      ReadoutSize.sm => SkotiqTypography.readoutSm,
    };
    final text = '${metric.value ?? kReadoutUnknown}${metric.unit ?? ''}';
    final value = _measure(text, valueStyle);
    final label = _measure(
      metric.label.toUpperCase(),
      SkotiqTypography.readoutLabel,
    );
    return value > label ? value : label;
  }

  double _measure(String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  List<_DeviceMetric> _getMetrics() {
    switch (widget.type) {
      case DeviceType.camera:
        return _cameraMetrics();

      case DeviceType.mount:
        return _mountMetrics();

      case DeviceType.focuser:
        return _focuserMetrics();

      case DeviceType.filterWheel:
        return _filterWheelMetrics();

      case DeviceType.guider:
        return _guiderMetrics();

      case DeviceType.rotator:
        return _rotatorMetrics();

      case DeviceType.dome:
        return _domeMetrics();

      case DeviceType.weather:
        return _weatherMetrics();

      case DeviceType.safetyMonitor:
        return _safetyMonitorMetrics();

      case DeviceType.switch_:
        return const [];
      case DeviceType.coverCalibrator:
        return _coverCalibratorMetrics();
    }
  }

  /// "Now" as seen by the card's own 5 s freshness clock
  /// (see `_startFreshnessTicker`).
  ///
  /// Freshness labels MUST derive from a clock, not from `DateTime.now()` read
  /// during a build that only happens when the value being aged is refreshed —
  /// that combination pinned "Last Checked" at "0s ago" permanently, including
  /// while polling was wedged.
  DateTime _tickNow() => _freshnessNow;
}

/// Marks a card whose device is connected but is NOT the device the active
/// profile assigns to that slot.
///
/// Discovery's "Add to profile" (persistent) and "Connect" (ephemeral) sit side
/// by side, and the resulting cards were pixel-identical to the profile
/// devices. A user who set up nine devices at dusk saw "9 connected" and
/// reasonably concluded the rig was configured; the next night four came up.
///
/// ONE 12 px muted line with the remedy as a link, not the amber paragraph:
/// the "Session only" chip in the header already carries the warning colour.
class _SessionOnlyNotice extends StatelessWidget {
  final SkotiqColors colors;
  final VoidCallback? onAddToProfile;

  const _SessionOnlyNotice({required this.colors, this.onAddToProfile});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(LucideIcons.info, size: 13, color: colors.textMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text.rich(
            TextSpan(
              text: 'Connected but not in this profile. ',
              children: [
                if (onAddToProfile != null)
                  WidgetSpan(
                    alignment: PlaceholderAlignment.baseline,
                    baseline: TextBaseline.alphabetic,
                    child: _AddToProfileLink(onTap: onAddToProfile!),
                  ),
              ],
            ),
            style: SkotiqTypography.caption.copyWith(
              color: colors.textMuted,
            ),
          ),
        ),
      ],
    );
  }
}

/// The inline "Add to profile" link inside [_SessionOnlyNotice].
class _AddToProfileLink extends StatelessWidget {
  final VoidCallback onTap;

  const _AddToProfileLink({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    // `enabled` and `onTap` both matter: a Semantics node marked `button` with
    // neither reports as DISABLED to AT-SPI, so a screen reader (and the audit
    // harness) sees a dead control where the link works fine with a mouse.
    return Semantics(
      button: true,
      enabled: true,
      label: 'Add to profile',
      onTap: onTap,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Text(
            'Add to profile',
            style: SkotiqTypography.caption.copyWith(color: colors.primary),
          ),
        ),
      ),
    );
  }
}

/// How old a safety reading may be before the card stops presenting it as the
/// current safety verdict.
///
/// The environmental poll runs every 5 s with a 4 s read cap, so a healthy cycle
/// completes well inside 10 s. 30 s therefore cannot fire on ordinary jitter but
/// still catches a wedged or unresponsive monitor within half a minute.
const Duration _safetyStatusStaleAfter = Duration(seconds: 30);

/// Side of the device panel's leading icon square (mockup: 32).
const double _deviceIconSquare = 32.0;

/// The glyph inside that square.
const double _deviceIconSize = 16.0;

/// Gap between the device panel's readouts (mockup: 20).
const double _deviceReadoutGap = SkotiqTokens.spaceXl;

/// The dense gap the readout row falls back to when the panel cannot seat the
/// 20 px scale.
const double _deviceReadoutGapDense = SkotiqTokens.spaceMd;

/// The focuser's step count.
///
/// Plain digits: the bundled fonts carry no thin space (U+2009), so a grouped
/// "25 000" rendered as `25<tofu>000` — a separator that is not there is worse
/// than no separator.
String? _stepCount(int? value) => value?.toString();
