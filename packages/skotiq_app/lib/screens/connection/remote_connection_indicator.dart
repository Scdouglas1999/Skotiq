import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_remote_protocol/client.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'package:go_router/go_router.dart';

import 'link_rig_actions.dart';
import 'rig_connect_entry.dart';
import '../../router/settings_sections.dart';
import 'share_session_dialog.dart';

import 'work_locally.dart';
import '../../router/app_routes.dart';
import 'package:skotiq_core/models.dart';
import '../../utils/snackbar_helper.dart';
import '../../localization/skotiq_localizations.dart';
import 'link_status.dart';

/// Compact pill-style indicator showing the live state of the
/// [NetworkBackend] WebSocket session. Designed for the mobile shell's
/// title-bar slot but reusable anywhere a small
/// "is the remote rig reachable?" chip is wanted.
///
/// When the current backend is not a [NetworkBackend] (e.g. the host
/// desktop running [FfiBackend], or a mobile session that hasn't paired
/// yet), the indicator renders a muted "Not connected" pill instead of
/// a green one — there is nothing remote to reach, so claiming
/// "Connected" would lie.
///
/// Tap to open a detail sheet that includes a "Reconnect now" button.
class RemoteConnectionIndicator extends ConsumerStatefulWidget {
  /// When true, render only the icon (used in tight AppBar slots).
  final bool compact;

  /// When true, render a [StatusDot] only — no pill, no label — in a
  /// touch-minimum square that opens the detail sheet. Used at the end of
  /// every phone header, where a labeled chip would crowd the page title.
  final bool dot;

  const RemoteConnectionIndicator({
    super.key,
    this.compact = false,
    this.dot = false,
  });

  @override
  ConsumerState<RemoteConnectionIndicator> createState() =>
      _RemoteConnectionIndicatorState();
}

class _RemoteConnectionIndicatorState
    extends ConsumerState<RemoteConnectionIndicator> {
  Duration? _latency;
  StreamSubscription<Duration>? _latencySubscription;
  HostLink? _trackedLink;

  /// The link the latency and heartbeat readings come from; readings that
  /// arrive after a host change are dropped.
  late final _links = ref.backendScopes(alive: () => mounted);
  Timer? _answerTimer;
  int? _unansweredSeconds;

  @override
  void initState() {
    super.initState();
    _attachToLink(ref.read(linkedHostLinkProvider));
  }

  @override
  void dispose() {
    _latencySubscription?.cancel();
    _answerTimer?.cancel();
    super.dispose();
  }

  /// Subscribe to the latency of the current link to the host. Resubscribes
  /// when a backend swap happens (connect / disconnect / reconnect creates a
  /// new instance).
  void _attachToLink(HostLink? hostLink) {
    if (identical(hostLink, _trackedLink)) return;
    final link = _links.beginLatest();
    _latencySubscription?.cancel();
    _latencySubscription = null;
    _answerTimer?.cancel();
    _answerTimer = null;
    _unansweredSeconds = null;
    if (hostLink != null) {
      _trackedLink = hostLink;
      _latency = hostLink.lastLatency;
      // On a failing Wi-Fi link the connection stays open while answers take
      // seconds to tens of seconds. Look at the heartbeat every second.
      _unansweredSeconds = unansweredSecondsFor(hostLink);
      _answerTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (link.isStale) return;
        final seconds = unansweredSecondsFor(hostLink);
        if (seconds != _unansweredSeconds) {
          setState(() => _unansweredSeconds = seconds);
        }
      });
      _latencySubscription = hostLink.latencyStream.listen((value) {
        if (link.isStale) return;
        setState(() => _latency = value);
      });
    } else {
      _trackedLink = null;
      if (_latency != null) {
        setState(() => _latency = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<HostLink?>(linkedHostLinkProvider, (_, next) {
      _attachToLink(next);
    });
    final hostLink = ref.watch(linkedHostLinkProvider);

    if (hostLink != null) {
      return StreamBuilder<BackendConnectionState>(
        stream: hostLink.connectionStateStream,
        initialData: hostLink.connectionState,
        builder: (context, snap) {
          final status = linkStatusFor(
            linkState: snap.data ?? hostLink.connectionState,
            unansweredSeconds: _unansweredSeconds,
            hostPlace: HostPlace.linked,
            linkedLaunch: true,
          );
          return _build(
            context,
            status,
            hostAddress: hostLink.serverHost,
          );
        },
      );
    }
    final hostPlace = ref.watch(backendProvider).hostPlace;
    // A launch linked to a host that has not answered yet has no backend to
    // ask, but it is linked: the host is unreachable, not "not linked".
    final target = hostPlace == HostPlace.demo
        ? null
        : ref.watch(remoteLaunchTargetProvider);
    return _build(
      context,
      linkStatusFor(
        linkState: null,
        unansweredSeconds: null,
        hostPlace: hostPlace,
        linkedLaunch: target != null,
      ),
      hostAddress: target?.host,
    );
  }

  Widget _build(
    BuildContext context,
    RemoteConnectionStatus status, {
    required String? hostAddress,
  }) {
    // The tap lived on a bare gesture wrapper, which publishes an action
    // and no role, so assistive tech read a live control as an inert
    // disabled panel. The flags are only published when given.
    final l10n = context.l10n;
    final description = status == RemoteConnectionStatus.demoRig
        ? l10n.text('linkChipDemoRigDetail')
        : hostAddress == null
            ? l10n.text('linkChipNotLinked')
            : '${LinkStatusLook.of(status).chipLabel(l10n, _unansweredSeconds)} · $hostAddress';
    return Tooltip(
      message: description,
      child: Semantics(
        button: true,
        enabled: true,
        label: l10n.text(
          'linkChipSemantics',
          params: {'description': description},
        ),
        child: GestureDetector(
          // The whole box is the target, not only the painted dot or chip.
          behavior: HitTestBehavior.opaque,
          onTap: () => _showDetails(context),
          child: status == RemoteConnectionStatus.demoRig &&
                  (widget.dot || widget.compact)
              ? _buildDemoBadge(context)
              : widget.dot
                  ? _buildDot(context, status)
                  : widget.compact
                      ? _buildCompact(context, status)
                      : _buildFull(context, status, hostAddress),
        ),
      ),
    );
  }

  /// A small "Demo" chip in place of the dot or the icon: a dot's color
  /// alone would not tell a screenshot of the demo rig from a real one.
  ///
  /// In compact chrome (a phone, a narrow window) the word is dropped: it
  /// would crowd the page title, and the tinted flask still sets it apart.
  Widget _buildDemoBadge(BuildContext context) {
    final showLabel = !ShellLayout.of(context).compactChrome;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: SkotiqTokens.minTouchTarget,
        minHeight: SkotiqTokens.minTouchTarget,
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: SkotiqTokens.spaceSm),
          child: SkotiqChip(
            label: showLabel ? 'Demo' : '',
            icon: LinkStatusLook.of(RemoteConnectionStatus.demoRig).chipIcon,
            tone: ChipTone.info,
          ),
        ),
      ),
    );
  }

  /// The link as a [StatusDot] centered in a touch-minimum square: live with
  /// its halo when connected, pulsing while the link is being made or the
  /// host is slow to answer.
  Widget _buildDot(BuildContext context, RemoteConnectionStatus status) {
    final pulsing = status == RemoteConnectionStatus.connecting ||
        status == RemoteConnectionStatus.reconnecting ||
        status == RemoteConnectionStatus.notAnswering;
    return SizedBox.square(
      dimension: SkotiqTokens.minTouchTarget,
      child: Center(
        child: StatusDot(
          color: LinkStatusLook.of(status).color(context),
          live: status == RemoteConnectionStatus.connected,
          variant: pulsing ? StatusDotVariant.urgent : StatusDotVariant.static,
        ),
      ),
    );
  }

  Widget _buildCompact(BuildContext context, RemoteConnectionStatus status) {
    final color = LinkStatusLook.of(status).color(context);
    // In the title bar this sits beside three plain icon buttons, so a filled
    // chip would make the RESTING state — "not connected to a server", the
    // normal state of a local install — read as the one selected control in the
    // row. The tint is meaningful when something is actually happening
    // (connected, retrying, offline, error), so it stays for those.
    final isResting = status == RemoteConnectionStatus.notConnected;
    return Container(
      padding: const EdgeInsets.all(SkotiqTokens.spaceSm),
      decoration: isResting
          ? const BoxDecoration()
          : SkotiqDecorations.statusChip(
              color,
              borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
              bordered: false,
            ),
      child: Icon(
        LinkStatusLook.of(status).chipIcon,
        size: SkotiqTokens.iconMd,
        color: color,
      ),
    );
  }

  Widget _buildFull(
    BuildContext context,
    RemoteConnectionStatus status,
    String? hostAddress,
  ) {
    final color = LinkStatusLook.of(status).color(context);
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SkotiqTokens.spaceMd,
        vertical: SkotiqTokens.spaceSm,
      ),
      decoration: SkotiqDecorations.statusChip(
        color,
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LinkStatusLook.of(status).chipIcon, size: 18, color: color),
          const SizedBox(width: 6),
          Text(
            LinkStatusLook.of(status).chipLabel(
              context.l10n,
              _unansweredSeconds,
            ),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (hostAddress != null) ...[
            Text(
              ' · $hostAddress',
              style: theme.textTheme.bodySmall?.copyWith(
                color: color.withValues(alpha: 0.75),
              ),
            ),
          ],
          if (status == RemoteConnectionStatus.connected &&
              _latency != null) ...[
            const SizedBox(width: 6),
            _LatencyBadge(latency: _latency!, baseColor: color),
          ],
        ],
      ),
    );
  }

  /// Opens the connection details.
  ///
  /// [showAdaptiveModal], not a bare bottom sheet: on the desktop this opens
  /// from the title bar at the TOP of the window, and a sheet welded to the
  /// opposite edge comes up clipped — the header visible and every control
  /// under it not. It centers on desktop like every other modal, and still
  /// presents as a sheet on a phone.
  void _showDetails(BuildContext context) =>
      unawaited(showRemoteConnectionSheet(context));
}

/// The link's detail sheet: its state, Reconnect now, another computer and
/// Disconnect. Every surface that shows the link opens this one.
Future<void> showRemoteConnectionSheet(BuildContext context) =>
    showAdaptiveModal<void>(
      context: context,
      designWidth: 460,
      builder: (_) => const _RemoteConnectionSheet(),
    );

class _LatencyBadge extends StatelessWidget {
  final Duration latency;
  final Color baseColor;

  const _LatencyBadge({
    required this.latency,
    required this.baseColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.extension<SkotiqColors>();
    final ms = latency.inMicroseconds / 1000.0;
    Color color;
    if (colors != null) {
      if (ms < 50) {
        color = colors.success;
      } else if (ms < 200) {
        color = colors.warning;
      } else {
        color = colors.error;
      }
    } else {
      color = baseColor;
    }
    return Text(
      '${ms.round()} ms',
      style: theme.textTheme.bodySmall?.copyWith(
        color: color.withValues(alpha: 0.9),
        fontFeatures: const [FontFeature.tabularFigures()],
        fontFamily: SkotiqTypography.fontFamilyMono,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _RemoteConnectionSheet extends ConsumerStatefulWidget {
  const _RemoteConnectionSheet();

  @override
  ConsumerState<_RemoteConnectionSheet> createState() =>
      _RemoteConnectionSheetState();
}

class _RemoteConnectionSheetState
    extends ConsumerState<_RemoteConnectionSheet> {
  bool _reconnecting = false;
  bool _disconnecting = false;

  /// The label column of the detail rows.
  static const double _detailLabelWidth = 100.0;

  /// The reconnect in progress; a host change drops it.
  late final _reconnects = ref.backendScopes(alive: () => mounted);
  ProviderSubscription<SkotiqBackend>? _backendSubscription;

  @override
  void initState() {
    super.initState();
    _backendSubscription = ref.listenManual<SkotiqBackend>(
      backendProvider,
      (previous, next) {
        if (!_reconnecting || previous == null || identical(previous, next)) {
          return;
        }
        _reconnects.cancelAll();
        if (mounted) setState(() => _reconnecting = false);
      },
    );
  }

  @override
  void dispose() {
    _backendSubscription?.close();
    super.dispose();
  }

  Future<void> _handleReconnect() async {
    if (_reconnecting) return;
    final reconnect = _reconnects.beginLatest();
    final hostLink = ref.read(linkedHostLinkProvider);
    if (hostLink == null) {
      if (mounted) {
        context.showInfoSnackBar(
          'No remote server is selected. Reconnect first.',
        );
      }
      return;
    }
    setState(() => _reconnecting = true);
    try {
      await hostLink.reconnectNow();
    } catch (e) {
      if (mounted && reconnect.isCurrent) {
        context.showErrorSnackBar('Reconnect failed: ${userFacingError(e)}');
      }
    } finally {
      if (reconnect.isCurrent) setState(() => _reconnecting = false);
    }
  }

  Future<void> _handleDisconnect() async {
    if (_disconnecting) return;
    setState(() => _disconnecting = true);
    try {
      await ref.read(backendProvider.notifier).disconnect();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() => _disconnecting = false);
      context.showErrorSnackBar('Disconnect blocked: ${userFacingError(e)}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = SkotiqColors.of(context);
    final activeBackend = ref.watch(backendProvider);
    final hostLink = ref.watch(linkedHostLinkProvider);
    final unansweredSeconds =
        hostLink == null ? null : unansweredSecondsFor(hostLink);
    final linkedLaunch = ref.watch(remoteLaunchTargetProvider);
    final status = linkStatusFor(
      linkState: hostLink?.connectionState,
      unansweredSeconds: unansweredSeconds,
      hostPlace: activeBackend.hostPlace,
      linkedLaunch: linkedLaunch != null,
    );
    final latency = hostLink?.lastLatency;
    final canSwitch = canSwitchRole(ref);
    final onPhone = ref.watch(launchRoleProvider) == LaunchRole.mobile;

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: SkotiqTokens.dialogPadding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  LinkStatusLook.of(status).headerIcon,
                  size: 32,
                  color: LinkStatusLook.of(status).color(context),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Connection status',
                        style: theme.textTheme.titleLarge?.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      Text(
                        _description(
                            status, hostLink, unansweredSeconds, linkedLaunch),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            if (hostLink != null) ...[
              if (linkedLaunch?.name != null &&
                  linkedLaunch!.name != hostLink.serverHost)
                _row(theme, colors, 'Computer', linkedLaunch.name!),
              _row(theme, colors, 'Host', hostLink.serverHost),
              _row(theme, colors, 'Port', hostLink.serverPort.toString()),
              _row(
                theme,
                colors,
                'Reachable via',
                TailnetDetector.isTailscaleEndpoint(hostLink.serverHost)
                    ? 'Tailscale, from anywhere'
                    : 'This network',
              ),
            ],
            if (latency != null && status == RemoteConnectionStatus.connected)
              _row(
                theme,
                colors,
                'Latency',
                '${(latency.inMicroseconds / 1000.0).round()} ms',
              ),
            const SizedBox(height: 16),
            if (hostLink != null &&
                status != RemoteConnectionStatus.notConnected)
              SizedBox(
                width: double.infinity,
                child: SkotiqButton(
                  onPressed: _reconnecting ? null : _handleReconnect,
                  icon: LucideIcons.refreshCw,
                  label: _reconnecting ? 'Reconnecting...' : 'Reconnect now',
                  // The next thing to do only while the link is down; on a
                  // live link it is a tool, not the sheet's main action.
                  variant: status == RemoteConnectionStatus.connected
                      ? ButtonVariant.secondary
                      : ButtonVariant.primary,
                ),
              ),
            // A desktop LAUNCHED linked cannot drop to "no backend" and be useful:
            // its role is fixed for the life of the process. Its way out is to
            // restart as this computer's own host, and its way in to the link's
            // settings is the Remote access page.
            if (linkedLaunch != null && canSwitch) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SkotiqButton(
                    key: const ValueKey('connectionSheet.manageLink'),
                    onPressed: () {
                      Navigator.of(context).pop();
                      GoRouter.maybeOf(context)
                          ?.goToSettings(SettingsSectionId.remoteAccess);
                    },
                    icon: LucideIcons.settings2,
                    label: 'Manage link',
                    variant: ButtonVariant.secondary,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SkotiqButton(
                    key: const ValueKey('connectionSheet.useThisComputer'),
                    onPressed: () => useThisComputerInstead(
                      context,
                      ref,
                      rigName: linkedLaunch.name,
                    ),
                    icon: LucideIcons.monitor,
                    label: 'Use this computer instead',
                    variant: ButtonVariant.ghost,
                  ),
                ),
              ),
            ] else if (hostLink == null &&
                activeBackend.hostPlace != HostPlace.none &&
                canSwitch)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SkotiqButton(
                    key: const ValueKey('connectionSheet.connectRig'),
                    onPressed: () {
                      Navigator.of(context).pop();
                      openRigConnect(context, ref);
                    },
                    icon: LucideIcons.link,
                    label: 'Connect to an imaging computer',
                    variant: ButtonVariant.secondary,
                  ),
                ),
              ),
            // Linked in the app (not launched linked): another computer is
            // the connect screen, as on the Not linked card.
            // On a phone, letting go of the link is how another computer is
            // linked: its connect screen comes up, so Disconnect says so.
            if (hostLink != null && linkedLaunch == null && !onPhone)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SkotiqButton(
                    key: const ValueKey('connectionSheet.otherRig'),
                    onPressed: () {
                      Navigator.of(context).pop();
                      openRigConnect(context, ref);
                    },
                    icon: LucideIcons.arrowLeftRight,
                    label: SkotiqLocalizations.of(context)
                        .text('connectionSheetOtherRig'),
                    variant: ButtonVariant.secondary,
                  ),
                ),
              ),
            if (hostLink != null &&
                linkedLaunch == null &&
                (status == RemoteConnectionStatus.connected ||
                    status == RemoteConnectionStatus.notAnswering))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SkotiqButton(
                    onPressed: _disconnecting ? null : _handleDisconnect,
                    icon: LucideIcons.logOut,
                    label: _disconnecting
                        ? 'Disconnecting...'
                        : onPhone
                            ? SkotiqLocalizations.of(context)
                                .text('connectionSheetDisconnectPhone')
                            : 'Disconnect',
                    variant: ButtonVariant.destructive,
                  ),
                ),
              ),
            // Sharing the session is an action ON this connection, so it lives
            // on the control that owns the connection.
            if (ref.watch(webServerStateProvider).isRunning)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SkotiqButton(
                    onPressed: () => showShareSessionDialog(context),
                    icon: SkotiqIcons.share,
                    label: 'Share this session',
                    variant: ButtonVariant.secondary,
                  ),
                ),
              ),
            // Linked to nothing: the way to a computer, as on Tonight's Not
            // linked card.
            if (hostLink == null && activeBackend.hostPlace == HostPlace.none)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SkotiqButton(
                    key: const ValueKey('connectionSheet.linkRig'),
                    onPressed: () {
                      Navigator.of(context).pop();
                      openRigConnect(context, ref);
                    },
                    icon: LucideIcons.link,
                    label:
                        SkotiqLocalizations.of(context).text('phoneLinkAction'),
                  ),
                ),
              ),
            // With no host at all, the way back to local mode, as on the shell
            // banner and Settings > Connection. Gated on the host place, not
            // on `status`: a local desktop is notConnected too, and is already
            // in local mode.
            if (activeBackend.hostPlace == HostPlace.none && canWorkLocally)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: WorkLocallyButton(
                  icon: LucideIcons.hardDrive,
                  fullWidth: true,
                ),
              ),
            // Every sheet has a way out, a local desktop's included.
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: SkotiqButton(
                  onPressed: () => Navigator.of(context).pop(),
                  label: 'Close',
                  variant: ButtonVariant.ghost,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(
    ThemeData theme,
    SkotiqColors colors,
    String label,
    String value,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceMd),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _detailLabelWidth,
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _description(
    RemoteConnectionStatus status,
    HostLink? hostLink,
    int? unansweredSeconds,
    RemoteLaunchTarget? linkedLaunch,
  ) {
    switch (status) {
      case RemoteConnectionStatus.connected:
        return 'Connected to ${hostLink?.serverHost ?? "server"}';
      case RemoteConnectionStatus.notAnswering:
        return '${hostLink?.serverHost ?? "The host"} has not answered for '
            '${unansweredSeconds ?? 0} s. What this screen shows may be out '
            'of date until it answers again.';
      case RemoteConnectionStatus.connecting:
        return 'Connecting to ${hostLink?.serverHost ?? "server"}...';
      case RemoteConnectionStatus.reconnecting:
        return 'Attempting to reconnect...';
      case RemoteConnectionStatus.serverOffline:
        if (hostLink == null && linkedLaunch != null) {
          final name = linkedLaunch.name;
          return name == null || name == linkedLaunch.host
              ? '${linkedLaunch.host} has not answered.'
              : '$name (${linkedLaunch.host}) has not answered.';
        }
        return 'The server stopped responding. Tap Reconnect to retry.';
      case RemoteConnectionStatus.error:
        return 'The server rejected the connection (e.g. version mismatch). '
            'Check the server logs and upgrade if needed.';
      case RemoteConnectionStatus.notConnected:
        return 'Not connected to a server';
      case RemoteConnectionStatus.demoRig:
        return 'This phone is running the demo rig: simulated equipment and '
            'synthetic frames, with no imaging computer. Turn it off in '
            'Settings > Replay & debug > Testing.';
    }
  }
}
