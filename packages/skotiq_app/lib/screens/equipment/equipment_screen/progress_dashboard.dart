// Connect-all progress strip, the header's connection chip, and the device grid.
part of '../equipment_screen.dart';

/// Renders one chip per device-type tracked by
/// [deviceConnectionProgressProvider]. Each chip shows the device type, the
/// outcome of the attempt, and a tooltip with the backend error message when
/// the connect attempt failed.
///
/// The strip hides itself completely when no sweep has been run yet (the
/// provider state is empty). After a sweep completes the chips remain
/// visible until [DeviceConnectionProgressNotifier.clear] is called, so the
/// user can review what failed without having to re-run "Connect All".
class _ConnectAllProgressStrip extends ConsumerWidget {
  const _ConnectAllProgressStrip({this.inset = EdgeInsets.zero});

  /// Space around the strip, kept only while it shows.
  final EdgeInsets inset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = SkotiqColors.of(context);
    final state = ref.watch(deviceConnectionProgressProvider);

    final devices = state.byDevice;
    if (devices.isEmpty) {
      return const SizedBox.shrink();
    }

    // Device-table order, so chips do not move between rebuilds. A guide
    // camera is counted with its guider, so it has a chip of its own only
    // when the profile names no guider.
    final entries = <DeviceConnectProgress>[
      for (final label in [
        for (final slot in deviceSlots) ...[
          if (slot.type == DeviceType.guider) guideCameraLabel,
          slot.noun,
        ],
      ])
        if (devices[label] case final event?) event,
    ];

    final failed = state.failures;

    return Padding(
      padding: inset.add(const EdgeInsets.only(bottom: SkotiqTokens.spaceLg)),
      child: SkotiqPanel(
        head: PanelHead(
          label: 'Last connect sweep',
          icon: LucideIcons.plugZap,
          trailing: [
            if (!state.isSweeping)
              SkotiqButton(
                label: 'Clear',
                size: ButtonSize.small,
                variant: ButtonVariant.ghost,
                onPressed: () =>
                    ref.read(deviceConnectionProgressProvider.notifier).clear(),
              ),
          ],
        ),
        // The headline is a SENTENCE, so it is body text under the eyebrow —
        // not the eyebrow itself, which PanelHead uppercases.
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _stripHeadline(state),
              style:
                  SkotiqTypography.bodySm.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: SkotiqTokens.spaceSm),
            Wrap(
              spacing: SkotiqTokens.spaceSm,
              runSpacing: SkotiqTokens.spaceSm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final event in entries)
                  _ConnectAllProgressChip(event: event, colors: colors),
              ],
            ),
            // Why each failed device did not come up, in words, next to the
            // chip that says it failed.
            for (final event in failed)
              Padding(
                padding: const EdgeInsets.only(top: SkotiqTokens.spaceSm),
                child: Text(
                  '${event.deviceType[0].toUpperCase()}'
                  '${event.deviceType.substring(1)}: '
                  '${ConnectAllFailure.fromProgress(event).detail}',
                  style: SkotiqTypography.bodySm.copyWith(color: colors.error),
                ),
              ),
            // Under the reasons rather than in the head, where it did not fit
            // beside the title in a 360 px list.
            if (!state.isSweeping && failed.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: SkotiqTokens.spaceSm),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SkotiqButton(
                    label: 'Retry failed',
                    icon: LucideIcons.refreshCw,
                    size: ButtonSize.small,
                    variant: ButtonVariant.secondary,
                    onPressed: () =>
                        ref.read(deviceServiceProvider).retryFailedConnects(),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Dates and scores the finished sweep.
  ///
  /// The strip is a RECORD — it survives until the operator clears it, so after
  /// a Disconnect All it sat undated next to a live "No devices connected"
  /// empty state still reading `${source} result` with four green `Connected`
  /// chips. A time and a score make it unmistakably the past.
  static String _stripHeadline(DeviceConnectionProgressState state) {
    if (state.isSweeping) return 'Connecting…';
    final scored =
        '${state.connectedCount} of ${state.byDevice.length} succeeded';
    final at = state.finishedAt;
    if (at == null) return '${state.source}: $scored';
    final hh = at.hour.toString().padLeft(2, '0');
    final mm = at.minute.toString().padLeft(2, '0');
    return '${state.source} at $hh:$mm: $scored';
  }
}

class _ConnectAllProgressChip extends StatelessWidget {
  final DeviceConnectProgress event;
  final SkotiqColors colors;

  const _ConnectAllProgressChip({
    required this.event,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    final (tone, label) = _statusVisuals(event.status);
    final chip = SkotiqChip(
      label: '${event.deviceType} · $label',
      icon: _iconForDeviceType(event.deviceType),
      tone: tone,
      dot: true,
    );

    if (event.status == DeviceConnectProgressStatus.failed &&
        event.errorMessage != null) {
      return Tooltip(
        message: event.errorMessage!,
        waitDuration: SkotiqTokens.durationNormal,
        child: chip,
      );
    }
    return chip;
  }

  /// Outcome words, not state words. `Connected` is what the device cards and
  /// the status bar say about NOW; a chip that outlives the sweep saying the
  /// same thing was read as live state and contradicted them after a
  /// disconnect. `Succeeded` / `Failed` can only be read as what the attempt
  /// did.
  static (ChipTone, String) _statusVisuals(DeviceConnectProgressStatus status) {
    switch (status) {
      case DeviceConnectProgressStatus.connecting:
        return (ChipTone.warning, 'Connecting');
      case DeviceConnectProgressStatus.connected:
        return (ChipTone.success, 'Succeeded');
      case DeviceConnectProgressStatus.failed:
        return (ChipTone.error, 'Failed');
    }
  }

  static IconData _iconForDeviceType(String label) {
    if (label == guideCameraLabel) return DeviceType.camera.icon;
    for (final slot in deviceSlots) {
      if (slot.noun == label) return slot.type.icon;
    }
    return LucideIcons.circle;
  }
}

/// `[dot] N connected` in the page header: the one place this screen states
/// how many devices are up.
class _ConnectionStatusSummary extends ConsumerWidget {
  const _ConnectionStatusSummary();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rig = ref.watch(rigDevicesProvider);
    final connectedCount = rig.connected;

    if (connectedCount == 0) {
      return const SkotiqChip(label: 'Nothing connected', dot: true);
    }

    // How many of those connections are NOT the profile's devices. Without this
    // the header read a green "9 connected" while the persistent bottom status
    // bar read "My Equipment 4/4" — two numbers, one screen, no explanation, and
    // the five extra devices silently vanished on the next launch.
    final sessionOnly = rig.sessionOnly.length;
    final offline = _offlineAssigned(rig);
    final chip = equipmentConnectionChip(rig);

    final connectedText =
        '$connectedCount device${connectedCount == 1 ? '' : 's'} connected';
    final offlineText = offline == 0
        ? ''
        : ' $offline of the active profile\'s devices '
            '${offline == 1 ? 'is' : 'are'} not connected.';
    return Tooltip(
      message: sessionOnly > 0
          ? '$connectedText, of which $sessionOnly '
              '${sessionOnly == 1 ? 'is' : 'are'} not saved to the active '
              'profile and will not reconnect on the next launch.$offlineText'
          : offline > 0
              ? '$connectedText.$offlineText'
              : '$connectedText, all saved to the active profile.',
      child: SkotiqChip(label: chip.label, tone: chip.tone, dot: true),
    );
  }
}

/// The profile's devices that are down. Counted per device, not as assigned
/// minus connected: session-only connections would hide them.
int _offlineAssigned(RigDevices rig) =>
    rig.devices.where((d) => d.assigned && !d.connected).length;

/// The header chip for a rig with at least one device connected: green only
/// when every device the active profile names is connected and every
/// connection is saved to it.
@visibleForTesting
({String label, ChipTone tone}) equipmentConnectionChip(RigDevices rig) {
  final offline = _offlineAssigned(rig);
  final sessionOnly = rig.sessionOnly.length;
  return (
    label: [
      '${rig.connected} connected',
      if (offline > 0) '$offline offline',
      if (sessionOnly > 0) '$sessionOnly unsaved',
    ].join(' · '),
    tone: sessionOnly > 0 || offline > 0 ? ChipTone.warning : ChipTone.success,
  );
}

class _DeviceDashboard extends ConsumerWidget {
  final EquipmentProfileModel? profile;

  /// Invoked by the empty state's Connect all, so the action is on the
  /// empty state itself and not only in the header.
  final void Function(EquipmentProfileModel) onConnectAll;

  /// Invoked when the empty state's action routes to the profile editor so the
  /// user can attach equipment without hunting through a menu.
  final void Function(EquipmentProfileModel) onEditProfile;

  /// Optional chrome rendered above the grid INSIDE this column's scroll view
  /// (narrow layout): the side panel's content, which has no column of its own
  /// below the shell breakpoint.
  final Widget? header;

  /// Rendered below the grid inside the same scroll view (narrow layout):
  /// readiness and health, which come after the devices there.
  final Widget? status;

  /// Chrome rendered BELOW the grid, inside the same scroll view. Used for the
  /// discovery drawer on viewports too short to seat it as a sibling (see
  /// [_EquipmentMainColumn._cardsAndDiscovery]).
  final Widget? footer;

  const _DeviceDashboard({
    this.profile,
    required this.onConnectAll,
    required this.onEditProfile,
    this.header,
    this.status,
    this.footer,
  });

  /// A scroll view hands its child UNBOUNDED height, which would trip the
  /// `Flexible` inside DiscoveryPanel's own column. Bounding the footer keeps
  /// that resolvable while still letting it size to its content.
  Widget? get _boundedFooter => footer == null
      ? null
      : ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 500),
          child: footer!,
        );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Which connected slots are NOT the profile's devices. Resolved here, where
    // the profile is already in scope, and handed to each card as a plain flag —
    // a single card must not depend on the profiles provider (on a remote backend
    // that starts a periodic host poll).
    final sessionOnlySlots = ref.watch(rigDevicesProvider).sessionOnly;
    bool adHoc(DeviceType slot) => sessionOnlySlots.contains(slot);

    final connectedCards = <Widget>[
      for (final slot in deviceSlots)
        // A device that is connecting or has dropped keeps its card, which
        // says so; only an empty slot has none. The switch's card is its
        // channel list (outlets, dew heaters), which needs it connected.
        if (ref.watch(slot.state.select((s) => s.connectionState))
            case final state
            when state == DeviceConnectionState.connected ||
                (state != DeviceConnectionState.disconnected &&
                    slot.type != DeviceType.switch_))
          slot.type == DeviceType.switch_
              ? const SwitchControlCard()
              : ConnectedDeviceCard(
                  key: switch (slot.type) {
                    DeviceType.camera => TourTarget.equipmentCameraCard.key,
                    DeviceType.mount => TourTarget.equipmentMountCard.key,
                    _ => null,
                  },
                  type: slot.type,
                  sessionOnly: adHoc(slot.type),
                  detail: slot.type == DeviceType.guider
                      ? _guideCameraDetail(profile)
                      : null,
                ),
    ];

    // No profile selected state.
    //
    // REMOTE (slave) mode: cards come from per-device state providers, not the
    // profile's slots, so a connected device must render even before the host's
    // profile hydrates (or if the host has devices but no active profile). Only
    // fall through to the "select a profile" empty-state when there is genuinely
    // nothing connected. Local/host keeps the original null-profile prompt.
    final isRemoteMode = ref.watch(isRemoteModeProvider);
    if (profile == null && (!isRemoteMode || connectedCards.isEmpty)) {
      return _EquipmentEmptyState(
        header: header,
        status: status,
        footer: _boundedFooter,
        child: EmptyState(
          icon: LucideIcons.layoutGrid,
          // The rail above already says no profile is selected; this says
          // what to do about it.
          title: 'Choose a profile',
          body: 'Its devices show here once one is chosen.',
          action: SkotiqButton(
            label: 'Open profiles',
            variant: ButtonVariant.secondary,
            size: ButtonSize.small,
            onPressed: () =>
                ref.read(equipmentTabIndexProvider.notifier).state = 1,
          ),
        ),
      );
    }

    // Nothing connected: ONE empty state, and the discovery drawer below it is
    // the way forward.
    if (connectedCards.isEmpty) {
      final p = profile!;
      final hasDevicesAssigned = p.hasAssignedDevices;

      return _EquipmentEmptyState(
        header: header,
        status: status,
        footer: _boundedFooter,
        child: hasDevicesAssigned
            ? EmptyState(
                icon: LucideIcons.unplug,
                title: 'Nothing is connected',
                body: 'Connect the equipment this profile assigns, or pick a '
                    'device from the list below.',
                // The header's Connect all is the page's primary; on a phone
                // the header has no actions, and this is the only one.
                action: SkotiqButton(
                  label: 'Connect all',
                  icon: LucideIcons.plug,
                  variant: Responsive.isPhone(context)
                      ? ButtonVariant.primary
                      : ButtonVariant.secondary,
                  size: ButtonSize.small,
                  onPressed: () => onConnectAll(p),
                ),
              )
            : EmptyState(
                icon: LucideIcons.plusCircle,
                title: 'This profile has no devices',
                body: 'Add equipment to the profile, or connect a device from '
                    'the list below.',
                action: SkotiqButton(
                  label: 'Edit profile',
                  icon: LucideIcons.pencil,
                  variant: ButtonVariant.secondary,
                  size: ButtonSize.small,
                  onPressed: () => onEditProfile(p),
                ),
              ),
      );
    }

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header != null) header!,
          Padding(
            padding: _bodyPadding(context),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const RunDashboardRecoveryBanner(),
                const _ProfileMismatchBanner(),
                const _ConnectAllProgressStrip(),
                _DeviceGrid(cards: connectedCards),
              ],
            ),
          ),
          if (status != null) status!,
          if (_boundedFooter != null) _boundedFooter!,
        ],
      ),
    );
  }
}

/// The built-in guider's guide camera, shown on the guider's card: it is
/// connected and counted with the guider rather than as a device of its own.
String? _guideCameraDetail(EquipmentProfileModel? profile) {
  final id = profile?.guideCameraId;
  if (id == null || id.isEmpty) return null;
  final name = profile!.guideCameraName?.trim();
  return 'Guide camera: ${name == null || name.isEmpty ? id : name}';
}

/// Lays the device panels out in a 3-column grid (2 then 1 as the column
/// narrows), with the rows of each run sharing a height so the grid is never
/// ragged, and an "add more" slot as the last cell.
class _DeviceGrid extends StatelessWidget {
  final List<Widget> cards;

  const _DeviceGrid({required this.cards});

  /// The grid gap, from the mockup.
  static const double spacing = SkotiqTokens.spaceLg;

  /// Narrowest a device panel may get before the grid drops a column.
  static const double minTileWidth = 300.0;

  /// Never more than three columns: the mockup's grid, and wider tiles only
  /// stretch the readouts apart.
  static const int maxColumns = 3;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : minTileWidth * maxColumns;
        final columns = ((available + spacing) / (minTileWidth + spacing))
            .floor()
            .clamp(1, maxColumns);

        // The cell width the panels are told about. They must not measure it
        // themselves: a LayoutBuilder has no intrinsic height, and these rows
        // are laid out inside an IntrinsicHeight so a row's panels share a
        // height.
        final tileWidth = (available - spacing * (columns - 1)) / columns;

        final cells = <Widget>[...cards, const _EmptySlotPanel()];
        final rows = <Widget>[];
        for (var start = 0; start < cells.length; start += columns) {
          final end = (start + columns).clamp(0, cells.length);
          final rowCells = cells.sublist(start, end);
          if (rows.isNotEmpty) rows.add(const SizedBox(height: spacing));
          rows.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < columns; i++) ...[
                    if (i > 0) const SizedBox(width: spacing),
                    Expanded(
                      child: i < rowCells.length
                          ? DeviceTileWidth(
                              width: tileWidth,
                              child: rowCells[i],
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: rows,
        );
      },
    );
  }
}

@visibleForTesting

/// "Add rotator, dome, flat panel, weather", naming only the kinds of
/// equipment not connected yet.
String addEquipmentLabel({
  required bool rotator,
  required bool dome,
  required bool flatPanel,
  required bool weather,
}) {
  final missing = [
    if (!rotator) 'rotator',
    if (!dome) 'dome',
    if (!flatPanel) 'flat panel',
    if (!weather) 'weather',
  ];
  return missing.isEmpty ? 'Add equipment' : 'Add ${missing.join(', ')}';
}

/// The "add more equipment" slot: an outlined panel, not a filled one, so it
/// reads as a gap in the grid rather than another device.
class _EmptySlotPanel extends ConsumerWidget {
  const _EmptySlotPanel();

  /// The slot never collapses below the height of a one-readout device panel.
  static const double minHeight = 150.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = SkotiqColors.of(context);
    bool on(DeviceConnectionState state) =>
        state == DeviceConnectionState.connected;
    final label = addEquipmentLabel(
      rotator:
          on(ref.watch(rotatorStateProvider.select((s) => s.connectionState))),
      dome: on(ref.watch(domeStateProvider.select((s) => s.connectionState))),
      flatPanel: on(ref.watch(
        coverCalibratorStateProvider.select((s) => s.connectionState),
      )),
      weather:
          on(ref.watch(weatherStateProvider.select((s) => s.connectionState))),
    );
    // See the note on the "Add to profile" link: a `button` node with no
    // `enabled`/`onTap` is reported DISABLED even though the InkWell beneath
    // it works.
    return Semantics(
      button: true,
      enabled: true,
      label: label,
      onTap: () => ref.read(discoveryScanRequestProvider.notifier).state++,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: SkotiqTokens.borderRadiusLg,
          onTap: () => ref.read(discoveryScanRequestProvider.notifier).state++,
          child: Container(
            constraints: const BoxConstraints(minHeight: minHeight),
            padding: SkotiqTokens.paddingLg,
            decoration: BoxDecoration(
              borderRadius: SkotiqTokens.borderRadiusLg,
              border: Border.all(color: colors.borderHighlight),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.plus,
                  size: SkotiqTokens.iconMd,
                  color: colors.textMuted,
                ),
                const SizedBox(height: SkotiqTokens.spaceSm),
                Text(
                  '$label…',
                  textAlign: TextAlign.center,
                  style: SkotiqTypography.bodySm.copyWith(
                    color: colors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A centered empty state that scrolls when the device column is shorter than
/// its content, keeping the narrow-layout header and the discovery drawer
/// reachable while nothing is connected.
class _EquipmentEmptyState extends StatelessWidget {
  final Widget child;
  final Widget? header;
  final Widget? status;
  final Widget? footer;

  const _EquipmentEmptyState({
    required this.child,
    this.header,
    this.status,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (header != null) header!,
              // The banners and the sweep record ride ABOVE the empty state:
              // a sweep that connected nothing is precisely when its
              // per-device failures are the thing to read, and hiding them
              // with the grid left the operator an empty page and no reason.
              const Padding(
                padding: EdgeInsets.fromLTRB(
                  SkotiqTokens.space2xl,
                  SkotiqTokens.spaceXl,
                  SkotiqTokens.space2xl,
                  0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RunDashboardRecoveryBanner(),
                    _ProfileMismatchBanner(),
                    _ConnectAllProgressStrip(),
                  ],
                ),
              ),
              Padding(
                padding: _bodyPadding(context),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    // The header has already consumed part of the viewport, so
                    // only the REMAINDER should be reserved for centering —
                    // otherwise the empty state pushes itself off the bottom.
                    minHeight: constraints.hasBoundedHeight && header == null
                        ? constraints.maxHeight - _bodyPadding(context).vertical
                        : 0,
                  ),
                  child: Center(child: child),
                ),
              ),
              if (status != null) status!,
              if (footer != null) footer!,
            ],
          ),
        );
      },
    );
  }
}
