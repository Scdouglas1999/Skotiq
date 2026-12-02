import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/settings.dart' show ConnectionRows;

import '../../../localization/skotiq_localizations.dart';
import '../../../utils/snackbar_helper.dart';
import '../../../tours/tour_target.dart';
import '../../connection/link_status.dart';
import '../../connection/rig_connect_entry.dart';
import '../../connection/work_locally.dart';
import '../../../widgets/indi_server_dialog.dart';
import 'admin_only.dart';
import 'connection_settings_alpaca_dialog.dart';
import 'settings_scope_notice.dart';
import 'settings_widgets.dart';

class ConnectionSettings extends ConsumerWidget {
  const ConnectionSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = SkotiqColors.of(context);
    final l10n = context.l10n;
    final backend = ref.watch(backendProvider);
    final hostLink = ref.watch(linkedHostLinkProvider);
    final isNetwork = hostLink != null;
    // The demo rig is not linked to anything: it offers the link as no
    // backend does.
    final isDisconnected = backend.hostPlace.offersLink;
    // The link's live state, not merely that a link exists: a link still
    // in its handshake, or rolled back, is not "Connected".
    final connState =
        ref.watch(networkBackendConnectionStateProvider).valueOrNull;
    final unansweredSeconds =
        ref.watch(hostUnansweredSecondsProvider).valueOrNull;
    final isConnected =
        isNetwork && connState == BackendConnectionState.connected;
    final settings = ref.watch(appSettingsProvider).valueOrNull;
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final platformCapabilities =
        PlatformCapabilityMatrix.forPlatform(Platform.operatingSystem);

    final linkedLaunch = ref.watch(remoteLaunchTargetProvider);
    final status = linkStatusFor(
      linkState:
          isNetwork ? connState ?? BackendConnectionState.connecting : null,
      unansweredSeconds: unansweredSeconds,
      hostPlace: backend.hostPlace,
      linkedLaunch: linkedLaunch != null,
    );
    final look = LinkStatusLook.of(status);
    final String serverAddress;
    var connectionStatus = look.settingsLabel(l10n);
    var statusColor = look.color(context);
    if (hostLink != null) {
      serverAddress = hostLink.address;
    } else if (status == RemoteConnectionStatus.serverOffline) {
      serverAddress = '${linkedLaunch!.host}:${linkedLaunch.port}';
    } else if (status == RemoteConnectionStatus.demoRig) {
      serverAddress = l10n.text('connectionNotLinkedDemo');
    } else if (isDisconnected) {
      serverAddress = l10n.text('connectionNotConnected');
    } else {
      serverAddress = l10n.text('connectionLocal');
      connectionStatus = l10n.text('connectionLocalMode');
      statusColor = colors.primary;
    }

    // A link without admin access can ask the host for full control here.
    final fullControl =
        hostRefusesAdminOnly(ref) ? relinkWithAdminAccess(context, ref) : null;

    return SettingsPage(
      key: TourTarget.settingsConnection.key,
      title: l10n.text(ConnectionRows.settingsConnection.title),
      description: l10n.text('connectionDescription'),
      children: [
        // This page keeps groups in both places: the link is this
        // computer's, discovery is the imaging host's.
        const SettingsScopeNotice(onHost: false, padding: _groupNoticePadding),
        SettingsSection(
          title: l10n.text(ConnectionRows.serverStatus.title),
          children: [
            SettingRow(
              title: l10n.text(ConnectionRows.statusRow.title),
              subtitle: serverAddress,
              // The link's own rows, which show only in the states they
              // describe.
              standsInFor: [
                if (!isNetwork) ConnectionRows.serverAddress,
                if (fullControl == null) ConnectionRows.fullControl,
                if (!(isDisconnected && canWorkLocally))
                  ConnectionRows.workLocally,
                if (!isConnected) ...const [
                  ConnectionRows.remoteFeatures,
                  ConnectionRows.refreshHost,
                ],
              ],
              trailing: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: SkotiqDecorations.emphasisSurface(
                  statusColor,
                  borderRadius: BorderRadius.circular(SkotiqTokens.radiusMd),
                ),
                child: Text(
                  connectionStatus,
                  style: SkotiqTypography.eyebrow.copyWith(
                    color: statusColor,
                  ),
                ),
              ),
            ),
            if (isNetwork)
              SettingRow(
                title: l10n.text(ConnectionRows.serverAddress.title),
                subtitle: l10n.text(ConnectionRows.serverAddress.subtitle!),
                trailing: SelectableText(
                  serverAddress,
                  style: SkotiqTypography.readoutXs.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
              ),
            if (fullControl != null)
              SettingRow(
                title: l10n.text(ConnectionRows.fullControl.title),
                subtitle: l10n.text(ConnectionRows.fullControl.subtitle!),
                stackWhenNarrow: true,
                trailing: SkotiqButton(
                  key: const ValueKey('connection.askFullControl'),
                  label: l10n.text('connectionFullControlAsk'),
                  icon: LucideIcons.keyRound,
                  variant: ButtonVariant.secondary,
                  size: ButtonSize.small,
                  onPressed: fullControl,
                ),
              ),
            SettingRow(
              title: l10n.text(
                isNetwork
                    ? 'connectionDisconnect'
                    : 'connectionConnectToServer',
              ),
              subtitle: l10n.text(
                isNetwork
                    ? 'connectionDisconnectDesc'
                    : 'connectionConnectDesc',
              ),
              trailing: SkotiqButton(
                label:
                    l10n.text(isNetwork ? 'connectionDisconnect' : 'connect'),
                variant: isNetwork
                    ? ButtonVariant.destructive
                    : ButtonVariant.primary,
                size: ButtonSize.small,
                onPressed: () =>
                    _handleConnectionAction(context, ref, isNetwork),
              ),
            ),
            // The only way out of a DisconnectedBackend was to relaunch:
            // `useLocalBackend()` had no UI caller anywhere in the app, so a
            // desktop that fell out of local mode stayed there, red banner and
            // all. Offer the way back on the platforms whose entry point runs
            // the rig locally — a phone has no local hardware to fall back to.
            if (isDisconnected && canWorkLocally)
              SettingRow(
                title: l10n.text(ConnectionRows.workLocally.title),
                subtitle: l10n.text(ConnectionRows.workLocally.subtitle!),
                trailing: const WorkLocallyButton(),
              ),
          ],
        ),
        if (settings != null)
          const SettingsScopeNotice(onHost: true, padding: _groupNoticePadding),
        if (settings != null)
          SettingsSection(
            title: l10n.text(ConnectionRows.discovery.title),
            children: [
              // INDI is a Linux/macOS device-protocol server; on Windows the
              // host/port knob is not applicable, so only offer it off-Windows.
              if (!Platform.isWindows)
                SettingRow(
                  title: l10n.text(ConnectionRows.indiAddress.title),
                  subtitle:
                      '${settings.indiServerHost}:${settings.indiServerPort}'
                      ' • ${l10n.text('connectionIndiAddressDesc')}',
                  trailing: SkotiqButton(
                    label: l10n.text('connectionConfigure'),
                    variant: ButtonVariant.secondary,
                    size: ButtonSize.small,
                    onPressed: () => showDialog<Map<String, dynamic>>(
                      context: context,
                      builder: (_) => const IndiServerDialog(),
                    ),
                  ),
                ),
              SettingRow(
                title: l10n.text(ConnectionRows.indiOnStartup.title),
                subtitle: l10n.text(ConnectionRows.indiOnStartup.subtitle!),
                trailing: SettingsSwitch(
                  value: settings.indiAutoConnect,
                  onChanged: settingsNotifier.setIndiAutoConnect,
                ),
              ),
              // The address row the "configured Alpaca server" below it always
              // referred to. Without it the address was permanently the stored
              // default (localhost:11111) even though the common Alpaca
              // deployment is an ASCOM Remote host elsewhere on the LAN.
              SettingRow(
                title: l10n.text(ConnectionRows.alpacaAddress.title),
                subtitle:
                    '${settings.alpacaServerHost}:${settings.alpacaServerPort}'
                    ' • ${l10n.text('connectionAlpacaAddressDesc')}',
                trailing: SkotiqButton(
                  label: l10n.text('connectionConfigure'),
                  variant: ButtonVariant.secondary,
                  size: ButtonSize.small,
                  onPressed: () => showDialog<Map<String, dynamic>>(
                    context: context,
                    builder: (_) => const AlpacaServerDialog(),
                  ),
                ),
              ),
              SettingRow(
                title: l10n.text(ConnectionRows.alpacaOnStartup.title),
                subtitle: l10n.text(ConnectionRows.alpacaOnStartup.subtitle!),
                trailing: SettingsSwitch(
                  value: settings.alpacaAutoDiscover,
                  onChanged: settingsNotifier.setAlpacaAutoDiscover,
                ),
              ),
              SettingRow(
                title: l10n.text(ConnectionRows.qhy.title),
                subtitle: _qhyDiscoverySubtitle(
                  l10n,
                  linked: isNetwork,
                  sdkAvailable: ref.watch(qhySdkAvailableProvider).valueOrNull,
                ),
                trailing: SettingsSwitch(
                  value: settings.qhyDiscoveryEnabled,
                  onChanged: settingsNotifier.setQhyDiscoveryEnabled,
                ),
              ),
            ],
          ),
        if (isConnected)
          SettingsSection(
            title: l10n.text(ConnectionRows.remoteFeatures.title),
            children: [
              SettingRow(
                title: l10n.text(ConnectionRows.refreshHost.title),
                subtitle: l10n.text(ConnectionRows.refreshHost.subtitle!),
                trailing: const _HostSettingsRefreshButton(),
              ),
            ],
          ),
        SettingsSection(
          // The capability matrix is computed from the LOCAL device's OS
          // (Platform.operatingSystem). In remote mode that is the tablet, not
          // the imaging host — so relabel to make clear whose driver support
          // this describes and avoid implying it is the rig's capabilities.
          title: l10n.text(
            isConnected
                ? 'connectionThisDeviceCapabilities'
                : 'connectionPlatformCapabilities',
          ),
          children: [
            _PlatformCapabilityMatrixView(
              report: platformCapabilities,
              isRemote: isConnected,
            ),
          ],
        ),
      ],
    );
  }

  void _handleConnectionAction(
      BuildContext context, WidgetRef ref, bool hasNetworkBackend) {
    if (hasNetworkBackend) {
      // Offer to tear down the installed network backend (whether it is live,
      // still connecting, or errored) before returning to the connect screen.
      var disconnecting = false;
      String? disconnectError;
      showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: Text(ctx.l10n.text('connectionDisconnectTitle')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ctx.l10n.text('connectionDisconnectBody')),
                if (disconnectError != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    disconnectError!,
                    style: SkotiqTypography.body.copyWith(
                      color: Theme.of(ctx).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              SkotiqButton(
                label: ctx.l10n.text('cancel'),
                variant: ButtonVariant.ghost,
                size: ButtonSize.small,
                onPressed: disconnecting ? null : () => Navigator.pop(ctx),
              ),
              SkotiqButton(
                label: ctx.l10n.text(
                  disconnecting
                      ? 'connectionDisconnecting'
                      : 'connectionDisconnect',
                ),
                variant: ButtonVariant.destructive,
                size: ButtonSize.small,
                onPressed: disconnecting
                    ? null
                    : () async {
                        setDialogState(() {
                          disconnecting = true;
                          disconnectError = null;
                        });
                        try {
                          await ref.read(backendProvider.notifier).disconnect();
                          if (ctx.mounted) Navigator.pop(ctx);
                        } catch (e) {
                          if (!ctx.mounted) return;
                          setDialogState(() {
                            disconnecting = false;
                            disconnectError = ctx.l10n.text(
                              'connectionDisconnectBlocked',
                              params: {'error': userFacingError(e)},
                            );
                          });
                        }
                      },
              ),
            ],
          ),
        ),
      );
    } else {
      openRigConnect(context, ref);
    }
  }
}

/// What the QHY switch does here. The QHY SDK runs on the computer that owns
/// the rig, so on a linked client the switch is the host's.
const _groupNoticePadding = EdgeInsets.only(bottom: SkotiqTokens.spaceSm);

String _qhyDiscoverySubtitle(
  SkotiqLocalizations l10n, {
  required bool linked,
  required bool? sdkAvailable,
}) {
  if (linked) return l10n.text('connectionQhyLinked');
  if (sdkAvailable == false) return l10n.text('connectionQhyNoSdk');
  return l10n.text('connectionQhyDesc');
}

class _HostSettingsRefreshButton extends ConsumerStatefulWidget {
  const _HostSettingsRefreshButton();

  @override
  ConsumerState<_HostSettingsRefreshButton> createState() =>
      _HostSettingsRefreshButtonState();
}

class _HostSettingsRefreshButtonState
    extends ConsumerState<_HostSettingsRefreshButton> {
  bool _refreshing = false;
  int _generation = 0;
  ProviderSubscription<SkotiqBackend>? _backendSubscription;

  @override
  void initState() {
    super.initState();
    _backendSubscription = ref.listenManual<SkotiqBackend>(
      backendProvider,
      (previous, next) {
        if (identical(previous, next)) return;
        _generation++;
        if (mounted && _refreshing) {
          setState(() => _refreshing = false);
        }
      },
    );
  }

  @override
  void dispose() {
    _generation++;
    _backendSubscription?.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    final authority = ref.read(backendProvider);
    final generation = ++_generation;
    setState(() => _refreshing = true);
    try {
      ref.invalidate(appSettingsProvider);
      await ref.read(appSettingsProvider.future);
      if (_isCurrent(generation, authority) && mounted) {
        context.showSuccessSnackBar(
          context.l10n.text('connectionHostRefreshed'),
        );
      }
    } catch (e) {
      if (_isCurrent(generation, authority) && mounted) {
        context.showErrorSnackBar(
          context.l10n.text(
            'connectionRefreshFailed',
            params: {'error': userFacingError(e)},
          ),
        );
      }
    } finally {
      if (_isCurrent(generation, authority)) {
        setState(() => _refreshing = false);
      }
    }
  }

  bool _isCurrent(int generation, SkotiqBackend authority) =>
      mounted &&
      _refreshing &&
      generation == _generation &&
      ref.backendScopeOver(authority).isCurrent;

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    // The spinner keeps the button's footprint while the fetch is in flight,
    // so the row does not reflow under the pointer.
    if (_refreshing) {
      return SizedBox.square(
        dimension: SkotiqTokens.iconButtonSize,
        child: Tooltip(
          message: context.l10n.text('connectionRefreshingHost'),
          child: Padding(
            padding: const EdgeInsets.all(SkotiqTokens.spaceSm),
            child: SkotiqSpinner(size: 16, color: colors.primary),
          ),
        ),
      );
    }
    return SkotiqIconButton(
      icon: LucideIcons.downloadCloud,
      tooltip: context.l10n.text('connectionRefreshHost'),
      onPressed: _refresh,
      color: colors.primary,
    );
  }
}

class _PlatformCapabilityMatrixView extends StatelessWidget {
  final PlatformCapabilityReport report;
  final bool isRemote;

  const _PlatformCapabilityMatrixView({
    required this.report,
    this.isRemote = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final platformLabel = _formatPlatform(report.platform);
    final narrow = SettingsFormScope.narrowOf(context);

    return Padding(
      padding: EdgeInsets.all(narrow ? 12 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.monitor,
                  size: narrow ? 16 : 18, color: colors.textSecondary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.l10n.text(
                    isRemote
                        ? 'connectionThisDevicePlatform'
                        : 'connectionCurrentPlatform',
                    params: {'platform': platformLabel},
                  ),
                  style: SkotiqTypography.buttonSm.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          if (isRemote) ...[
            const SizedBox(height: 6),
            Text(
              context.l10n.text('connectionDriverSupportNote'),
              style: SkotiqTypography.caption.copyWith(
                color: colors.textMuted,
              ),
            ),
          ],
          const SizedBox(height: 12),
          ...report.drivers.map(
            (driver) => _PlatformCapabilityRow(
              driver: driver,
              platform: report.platform,
            ),
          ),
        ],
      ),
    );
  }

  String _formatPlatform(String platform) {
    switch (platform) {
      case PlatformCapabilityMatrix.windows:
        return 'Windows';
      case PlatformCapabilityMatrix.linux:
        return 'Linux';
      case PlatformCapabilityMatrix.macos:
        return 'macOS';
      default:
        return platform;
    }
  }
}

class _PlatformCapabilityRow extends StatelessWidget {
  final PlatformDriverCapability driver;
  final String platform;
  const _PlatformCapabilityRow({
    required this.driver,
    required this.platform,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final status = driver.statusFor(platform);
    final statusColor = _statusColor(colors, status);
    final statusLabel = context.l10n.text(_statusLabelKey(status));
    // Label beside the details where there is room, above them where not.
    final narrow = SettingsFormScope.narrowOf(context);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: EdgeInsets.all(narrow ? 10 : 12),
      decoration: BoxDecoration(
        color: colors.well.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
        border: Border.all(color: colors.border.withValues(alpha: 0.6)),
      ),
      child: narrow
          ? _buildStacked(statusColor, statusLabel)
          : _buildSideBySide(statusColor, statusLabel),
    );
  }

  Color _statusColor(SkotiqColors colors, String status) {
    switch (status) {
      case 'available':
        return colors.success;
      case 'capability-gated':
        return colors.warning;
      default:
        return colors.error;
    }
  }

  String _statusLabelKey(String status) {
    switch (status) {
      case 'available':
        return 'connectionDriverAvailable';
      case 'capability-gated':
        return 'connectionDriverGated';
      default:
        return 'connectionDriverUnsupported';
    }
  }

  Widget _buildSideBySide(Color statusColor, String statusLabel) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 118,
          child: _DriverLabel(
            driver: driver,
            statusColor: statusColor,
            statusLabel: statusLabel,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: _DriverDetails(
            driver: driver,
            platform: platform,
          ),
        ),
      ],
    );
  }

  Widget _buildStacked(Color statusColor, String statusLabel) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DriverLabel(
          driver: driver,
          statusColor: statusColor,
          statusLabel: statusLabel,
        ),
        const SizedBox(height: 8),
        _DriverDetails(
          driver: driver,
          platform: platform,
        ),
      ],
    );
  }
}

class _DriverLabel extends StatelessWidget {
  final PlatformDriverCapability driver;
  final Color statusColor;
  final String statusLabel;

  const _DriverLabel({
    required this.driver,
    required this.statusColor,
    required this.statusLabel,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          driver.label,
          style: SkotiqTypography.caption.copyWith(
            fontWeight: FontWeight.w700,
            color: colors.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: SkotiqDecorations.chip(colors, tone: statusColor),
          child: Text(
            statusLabel,
            style: SkotiqTypography.eyebrow.copyWith(
              color: statusColor,
            ),
          ),
        ),
      ],
    );
  }
}

class _DriverDetails extends StatelessWidget {
  final PlatformDriverCapability driver;
  final String platform;
  const _DriverDetails({
    required this.driver,
    required this.platform,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final unsupportedReason =
        driver.isAvailableOn(platform) ? null : driver.unsupportedReason;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          driver.notes,
          style: SkotiqTypography.caption.copyWith(
            color: colors.textSecondary,
          ),
        ),
        if (unsupportedReason != null) ...[
          const SizedBox(height: 4),
          Text(
            unsupportedReason,
            style: SkotiqTypography.caption.copyWith(
              color: colors.warning,
            ),
          ),
        ],
        const SizedBox(height: 4),
        Text(
          driver.deviceCoverage,
          style: SkotiqTypography.captionSm.copyWith(
            color: colors.textMuted,
          ),
        ),
      ],
    );
  }
}
