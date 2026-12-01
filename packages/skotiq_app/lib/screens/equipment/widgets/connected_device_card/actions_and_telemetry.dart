part of '../connected_device_card.dart';

extension _ConnectedDeviceActionsAndTelemetry on _ConnectedDeviceCardState {
  /// The actions of a card whose device failed: try it again, or take it off
  /// the screen. A device that is still connecting has none.
  Widget _buildFailedActionsRow() {
    final canRetry = _slot.retryDeviceId != null;
    return Row(
      children: [
        if (canRetry)
          SkotiqButton(
            label: 'Retry',
            icon: LucideIcons.refreshCw,
            size: ButtonSize.small,
            variant: ButtonVariant.secondary,
            isLoading: _deviceCommandInFlight,
            onPressed: _anyCommandInFlight ? null : _retryConnect,
          ),
        const Spacer(),
        SkotiqButton(
          label: 'Remove',
          size: ButtonSize.small,
          variant: ButtonVariant.ghost,
          onPressed: _anyCommandInFlight ? null : _removeFailedDevice,
        ),
      ],
    );
  }

  /// One attempt, no loop: a second failure shows on the card again and the
  /// user decides what to do next.
  Future<void> _retryConnect() async {
    final retryId = _slot.retryDeviceId;
    if (widget.type == DeviceType.camera &&
        retryId != null &&
        !await askCameraConsentBeforeConnect(
          context,
          deviceId: retryId,
          deviceName: _slot.deviceName,
        )) {
      return;
    }
    if (!mounted) return;
    final command = _beginDeviceCommand();
    if (command == null) return;
    try {
      await ref.read(deviceServiceProvider).retryConnect(widget.type);
    } catch (e) {
      if (mounted) {
        context.showErrorSnackBar(
          'The ${widget.type.noun} still did not connect: '
          '${connectFailureReason(e)}',
        );
      }
    } finally {
      _finishCommand(command);
    }
  }

  /// Let go of a device that failed. A slot the driver no longer holds is
  /// simply cleared; a driver that will not let go is reported and the card
  /// stays, because the device may still be held open.
  Future<void> _removeFailedDevice() async {
    try {
      await ref.read(deviceServiceProvider).disconnect(widget.type);
    } on DeviceNotConnectedException {
      ref.read(widget.type.slot.notifier).setDisconnected();
    } catch (e) {
      if (mounted) {
        context.showErrorSnackBar(
          'Could not release the ${widget.type.noun}: '
          '${connectFailureReason(e)}',
        );
      }
    }
  }

  Widget _buildActionsRow(SkotiqColors colors) {
    final settingsAction = _resolveSettingsAction();
    final actions =
        _buildDeviceActions(colors).where((w) => w is! SizedBox).toList();

    // A ROW, never a Wrap, and the buttons are NOT flexible: a wrapped action
    // row left a lone icon stranded on a second line, and flexible buttons
    // split the slack with the Spacer and ellipsised "Cool to -10.0 °C" to
    // "Cool t…". The row measures instead: buttons keep their natural width
    // and stop being inline the moment the next one would not fit, with
    // everything else behind one `more-vertical` menu.
    //
    // The width comes from [DeviceTileWidth], not a LayoutBuilder — see the
    // note there.
    final trailing = <Widget>[
      if (settingsAction != null)
        SkotiqIconButton(
          icon: LucideIcons.settings2,
          tooltip: 'Settings',
          size: IconButtonSize.sm,
          onPressed: _anyCommandInFlight ? null : settingsAction,
        ),
    ];

    // The glyph buttons are 28 px on a desktop pointer but grow to the 48 dp
    // touch floor on a phone (SkotiqIconButton), so the budget must use
    // the width they REALLY take or the row overflows by the difference.
    final glyphWidth = SkotiqTouchTarget.minExtent(
      context,
      desktopExtent: SkotiqTokens.iconButtonSizeSm,
    );
    var budget = DeviceTileWidth.of(context) -
        SkotiqTokens.spaceLg * 2 -
        glyphWidth -
        trailing.length * (glyphWidth + _deviceActionGap);

    final inline = <Widget>[];
    for (final action in actions) {
      if (inline.length >= _maxInlineActions) break;
      final needed =
          _actionWidth(action) + (inline.isEmpty ? 0 : _deviceActionGap);
      if (needed > budget) break;
      budget -= needed;
      inline.add(action);
    }
    final overflowed = actions.sublist(inline.length);

    return Row(
      children: [
        for (var i = 0; i < inline.length; i++) ...[
          if (i > 0) const SizedBox(width: _deviceActionGap),
          inline[i],
        ],
        const Spacer(),
        for (final control in trailing) ...[
          control,
          const SizedBox(width: _deviceActionGap),
        ],
        _DeviceOverflowMenu(
          extraActions: overflowed,
          isExpanded: _isExpanded,
          onToggleDetails: _toggleExpanded,
          onDisconnect: _anyCommandInFlight
              ? null
              : widget.onDisconnect ?? () => _handleDisconnect(),
        ),
      ],
    );
  }

  /// Width [action] needs at its natural size. Measured from the real label,
  /// not guessed: a device action's label carries live values ("Cool to
  /// -10.0 °C") whose width changes with the reading.
  double _actionWidth(Widget action) {
    if (action is _FilterDropdown) return _FilterDropdown.width;
    if (action is! _ActionButton) return _unmeasurableActionWidth;
    final painter = TextPainter(
      text: TextSpan(
        text: action.label,
        style: SkotiqTypography.buttonSm,
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width + _actionButtonPadding;
  }

  /// Returns the settings action for the current device type, or `null` if
  /// this device type has no real settings to expose from the card.
  ///
  /// Wiring matrix:
  ///
  /// | Device          | Gear visible? | Action                                    |
  /// |-----------------|---------------|-------------------------------------------|
  /// | camera          | yes           | local cooling-target dialog               |
  /// | filterWheel     | yes (if      | injected `widget.onSettings`              |
  /// |                 | injected)     | (parent opens ProfileEditorDialog where   |
  /// |                 |               | per-filter offsets are edited)            |
  /// | mount           | no            | no slew-rate / park-position widget yet   |
  /// | focuser         | no            | no step-size / max-position widget yet    |
  /// | rotator         | no            | no sky-PA preset widget yet               |
  /// | dome            | no            | no park/home/follow-mount widget yet      |
  /// | coverCalibrator | yes, if light | local brightness dialog                    |
  /// | guider          | no            | no per-card settings (config in Imaging)  |
  /// | weather         | no            | read-only telemetry                       |
  /// | safetyMonitor   | no            | read-only                                 |
  ///
  /// No stubs or placeholders: unwired gears stay hidden
  /// — we never display a settings affordance that does nothing or that opens
  /// an empty dialog. When a real device-specific settings widget for one of
  /// the unwired entries is added under
  /// `packages/skotiq_app/lib/screens/equipment/widgets/`, route to it
  /// from this switch.
  ///
  /// An externally-injected `widget.onSettings` always wins, allowing the
  /// equipment screen (which knows the active profile) to wire filter-wheel
  /// offsets editing without making the card itself profile-aware.
  VoidCallback? _resolveSettingsAction() {
    final injected = widget.onSettings;
    if (injected != null) {
      return injected;
    }
    switch (widget.type) {
      case DeviceType.camera:
        return () {
          final targetTemp = ref.read(cameraStateProvider).targetTemp;
          _showCoolingTempDialog(targetTemp);
        };
      case DeviceType.mount:
        return _showMountSettingsDialog;
      case DeviceType.focuser:
        return _showFocuserSettingsDialog;
      case DeviceType.rotator:
        return _showRotatorSettingsDialog;
      case DeviceType.dome:
        return _showDomeSettingsDialog;
      case DeviceType.coverCalibrator:
        final state = ref.watch(coverCalibratorStateProvider);
        final capabilities = ref.watch(
          equipmentCoverCalibratorCapabilitiesProvider(state.deviceId ?? ''),
        );
        return gateCapability(
          capabilities,
          (caps) => caps.calibratorPresent,
        )
            ? _showCoverCalibratorSettingsDialog
            : null;
      case DeviceType.filterWheel:
      // Read-only / no per-card settings.
      case DeviceType.guider:
      case DeviceType.weather:
      case DeviceType.switch_:
      case DeviceType.safetyMonitor:
        return null;
    }
  }

  List<Widget> _buildDeviceActions(SkotiqColors colors) {
    switch (widget.type) {
      case DeviceType.camera:
        return _cameraActions(colors);

      case DeviceType.mount:
        return _mountActions(colors);

      case DeviceType.focuser:
        return _focuserActions(colors);

      case DeviceType.filterWheel:
        return _filterWheelActions(colors);

      case DeviceType.guider:
        return _guiderActions(colors);

      case DeviceType.rotator:
        return _rotatorActions(colors);

      case DeviceType.dome:
        return _domeActions(colors);

      case DeviceType.weather:
        return [];

      case DeviceType.safetyMonitor:
        return _safetyMonitorActions(colors);

      // The switch has its own card, [SwitchControlCard].
      case DeviceType.switch_:
        return const [];
      case DeviceType.coverCalibrator:
        return _coverCalibratorActions(colors);
    }
  }

  Widget _buildExpandedContent(SkotiqColors colors) {
    return Padding(
      padding: const EdgeInsets.only(top: SkotiqTokens.spaceMd),
      child: Container(
        padding: SkotiqTokens.paddingMd,
        decoration: SkotiqDecorations.well(colors),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            KeyValueList(rows: _buildExpandedTelemetry(colors)),
            // Asked for only while the details are open: on a linked client
            // each card's answer is a request to the host.
            if (_isExpanded)
              if (_slot.deviceId case final deviceId?
                  when deviceId.isNotEmpty) ...[
                const SizedBox(height: SkotiqTokens.spaceMd),
                _DeviceQuirksSection(deviceId: deviceId),
              ],
          ],
        ),
      ),
    );
  }

  List<(String, String)> _buildExpandedTelemetry(SkotiqColors colors) {
    switch (widget.type) {
      case DeviceType.camera:
        return _cameraTelemetry(colors);

      case DeviceType.mount:
        return _mountTelemetry(colors);

      case DeviceType.focuser:
        return _focuserTelemetry(colors);

      case DeviceType.filterWheel:
        return _filterWheelTelemetry(colors);

      case DeviceType.guider:
        return _guiderTelemetry(colors);

      case DeviceType.rotator:
        return _rotatorTelemetry(colors);

      case DeviceType.dome:
        return _domeTelemetry(colors);

      case DeviceType.weather:
        return _weatherTelemetry(colors);

      case DeviceType.safetyMonitor:
        return _safetyMonitorTelemetry(colors);

      case DeviceType.switch_:
        return const [];
      case DeviceType.coverCalibrator:
        return _coverCalibratorTelemetry(colors);
    }
  }
}

/// Gap between a device panel's action controls (mockup: 6).
const double _deviceActionGap = 6.0;

/// How many device actions stay inline before the rest go behind the menu.
const int _maxInlineActions = 2;

/// A small button's horizontal padding plus its border, added to the measured
/// label width (05 §6: small = 28 high, 10 padding a side).
const double _actionButtonPadding = 22.0;

/// Width assumed for an action this row cannot measure, so an unmeasurable
/// control is never assumed free.
const double _unmeasurableActionWidth = 120.0;

/// The `⋮` at the end of a device panel's action row: the actions that did not
/// fit inline, the details toggle, and Disconnect.
class _DeviceOverflowMenu extends StatefulWidget {
  /// Device actions pushed out of the inline row. Only `_ActionButton`s carry
  /// a label, so anything else is skipped rather than shown as a blank item.
  final List<Widget> extraActions;
  final bool isExpanded;
  final VoidCallback onToggleDetails;
  final VoidCallback? onDisconnect;

  const _DeviceOverflowMenu({
    required this.extraActions,
    required this.isExpanded,
    required this.onToggleDetails,
    required this.onDisconnect,
  });

  @override
  State<_DeviceOverflowMenu> createState() => _DeviceOverflowMenuState();
}

class _DeviceOverflowMenuState extends State<_DeviceOverflowMenu> {
  final GlobalKey _anchorKey = GlobalKey();

  Future<void> _open() async {
    final anchor = _anchorKey.currentContext;
    if (anchor == null) return;
    final extras = <_ActionButton>[
      for (final action in widget.extraActions)
        if (action is _ActionButton) action,
    ];

    final chosen = await showMenu<VoidCallback>(
      context: context,
      position: menuPositionBelowWidget(anchor),
      items: <PopupMenuEntry<VoidCallback>>[
        for (final action in extras)
          PopupMenuItem<VoidCallback>(
            value: action.onTap,
            enabled: action.onTap != null,
            child: Text(action.label),
          ),
        if (extras.isNotEmpty) const PopupMenuDivider(),
        PopupMenuItem<VoidCallback>(
          value: widget.onToggleDetails,
          child: Text(widget.isExpanded ? 'Hide details' : 'Show details'),
        ),
        PopupMenuItem<VoidCallback>(
          value: widget.onDisconnect,
          enabled: widget.onDisconnect != null,
          child: const Text('Disconnect'),
        ),
      ],
    );
    if (!mounted || chosen == null) return;
    chosen();
  }

  @override
  Widget build(BuildContext context) {
    return SkotiqIconButton(
      key: _anchorKey,
      icon: LucideIcons.moreVertical,
      tooltip: 'More actions',
      size: IconButtonSize.sm,
      onPressed: _open,
    );
  }
}
