// Saved servers screen: every rig this phone paired with, so the operator can
// move between rigs without searching or pairing again.
//
//   * Tap a row: the row goes to the connect flow (RigConnectionService),
//     which links or says on the connection screen why not.
//   * Long-press: rename, edit notes, remove, connect over Tailscale.
//   * "Add a server": back to the connection screen's search, scan and
//     address actions ([onAddServer]); each saves the rig once linked.
//   * Pull to refresh: asks each saved host's /api/info for the
//     reachability dots.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LengthLimitingTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_remote_protocol/client.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../services/saved_servers_service.dart';
import 'package:skotiq_app/utils/snackbar_helper.dart';

/// Async snapshot of the saved-server list — drives the screen state.
final _savedServersListProvider = FutureProvider.autoDispose<List<SavedServer>>(
  (ref) async {
    final service = ref.watch(savedServersServiceProvider);
    return service.loadAll();
  },
);

/// Per-entry reachability cache keyed by [SavedServer.id]. We populate
/// it lazily on screen first build and on pull-to-refresh; the screen
/// doesn't auto-ping on a timer because every saved row would spawn an
/// HTTP request as soon as the screen opens.
class _ReachabilityNotifier extends StateNotifier<Map<String, bool?>> {
  _ReachabilityNotifier() : super(const {});

  void setStatus(String id, bool? reachable) {
    state = {...state, id: reachable};
  }

  void clearAll() {
    state = const {};
  }
}

final _reachabilityProvider =
    StateNotifierProvider.autoDispose<
      _ReachabilityNotifier,
      Map<String, bool?>
    >((ref) => _ReachabilityNotifier());

/// Saved-server list screen.
///
/// [onAddServer] launches the existing pairing flow — provided by the
/// caller (`main.dart`'s connection shell) so we don't fork the QR /
/// manual-entry plumbing.
///
/// [onServerSelected] fires AFTER the BackendNotifier.connect call
/// resolves for a saved entry. Most callers pop back to the dashboard
/// here; tests pass a no-op.
class SavedServersScreen extends ConsumerStatefulWidget {
  /// Async callback that runs the existing pairing flow and returns
  /// the freshly-paired record (or `null` if the user canceled).
  final Future<SavedServer?> Function(BuildContext context)? onAddServer;

  /// Called after a saved entry successfully reconnects. `null` lets
  /// the screen close via the default Navigator.pop.
  final void Function(BuildContext context, SavedServer server)?
  onServerSelected;

  const SavedServersScreen({
    super.key,
    this.onAddServer,
    this.onServerSelected,
  });

  @override
  ConsumerState<SavedServersScreen> createState() => _SavedServersScreenState();
}

class _SavedServersScreenState extends ConsumerState<SavedServersScreen> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final l10n = context.l10n;
    final asyncList = ref.watch(_savedServersListProvider);
    final reachability = ref.watch(_reachabilityProvider);
    final canPop = Navigator.of(context).canPop();

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              constraints: const BoxConstraints(
                minHeight: ShellChromeMetrics.pageHeaderHeightNarrow,
              ),
              padding: const EdgeInsets.symmetric(
                horizontal: SkotiqTokens.spaceMd,
              ),
              decoration: BoxDecoration(
                color: colors.background,
                border: Border(bottom: BorderSide(color: colors.border)),
              ),
              child: Row(
                children: [
                  if (canPop) ...[
                    SkotiqIconButton(
                      icon: LucideIcons.arrowLeft,
                      tooltip: l10n.text('back'),
                      size: IconButtonSize.sm,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: SkotiqTokens.spaceXs),
                  ],
                  Icon(
                    LucideIcons.server,
                    size: SkotiqTokens.iconRail,
                    color: colors.textSecondary,
                  ),
                  const SizedBox(width: SkotiqTokens.spaceSm),
                  Expanded(
                    child: Text(
                      l10n.text('savedServersTitle'),
                      style: SkotiqTypography.pageTitle.copyWith(
                        color: colors.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (widget.onAddServer != null)
                    SkotiqButton(
                      icon: LucideIcons.plus,
                      label: l10n.text('savedServersAdd'),
                      size: PageHeader.actionButtonSize,
                      onPressed: _busy ? null : _handleAddServer,
                    ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: asyncList.when(
                    loading: () => const Center(
                      child: SkotiqMark(
                        motion: SkotiqMarkMotion.loading,
                        size: 36,
                      ),
                    ),
                    error: (e, _) => EmptyState.error(
                      title: l10n.text('savedServersTitle'),
                      body: l10n.text(
                        'savedServersLoadError',
                        params: {'error': userFacingError(e)},
                      ),
                      onRetry: () => ref.invalidate(_savedServersListProvider),
                    ),
                    data: (servers) {
                      if (servers.isEmpty) {
                        return EmptyState(
                          icon: LucideIcons.server,
                          title: l10n.text('savedServersEmptyTitle'),
                          body: l10n.text('savedServersEmptyBody'),
                        );
                      }
                      return RefreshIndicator(
                        onRefresh: () => _refreshReachability(servers),
                        child: ListView.separated(
                          padding: const EdgeInsets.symmetric(
                            vertical: SkotiqTokens.spaceSm,
                          ),
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: servers.length,
                          separatorBuilder: (_, __) =>
                              Divider(height: 1, color: colors.border),
                          itemBuilder: (context, index) {
                            final server = servers[index];
                            final reach = reachability[server.id];
                            return _SavedServerRow(
                              server: server,
                              reachable: reach,
                              busy: _busy,
                              colors: colors,
                              onTap: () => _activateServer(server),
                              onLongPress: () => _showRowMenu(server),
                            );
                          },
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _refreshReachability(List<SavedServer> servers) async {
    // Concurrent pings so the indicator refresh feels snappy. The
    // remote-protocol package's testServerConnection has a built-in 5s
    // timeout; we cap the whole batch at 6s so the spinner doesn't
    // hang on an unreachable host.
    final notifier = ref.read(_reachabilityProvider.notifier);
    final futures = <Future<void>>[];
    for (final s in servers) {
      futures.add(_pingOne(s, notifier));
    }
    await Future.wait(futures).timeout(
      const Duration(seconds: 6),
      onTimeout: () {
        // Outstanding pings keep running in the background; the
        // notifier will update each one as it lands. Don't propagate
        // the timeout — the user's pull-to-refresh is already done.
        return <void>[];
      },
    );
  }

  Future<void> _pingOne(SavedServer s, _ReachabilityNotifier notifier) async {
    // A relay row's host:port is a synthetic loopback placeholder — there's
    // nothing to probe without first opening the tunnel (which would be a
    // full connect, not a cheap pull-to-refresh ping). Leave it as unknown.
    if (s.isRelay) {
      notifier.setStatus(s.id, null);
      return;
    }
    try {
      final token = await ref.read(savedServersServiceProvider).tokenFor(s.id);
      final ok = await EnhancedSkotiqDiscovery.testServerConnection(
        s.host,
        s.port,
        authToken: token,
        scheme: s.scheme,
      );
      if (!mounted) return;
      notifier.setStatus(s.id, ok);
    } catch (_) {
      if (!mounted) return;
      notifier.setStatus(s.id, false);
    }
  }

  /// Hands a saved server to the connect flow, which checks the host, pairs
  /// again when the host no longer knows this phone, and links. Whether it
  /// linked or not, the list then closes onto the connection screen, which
  /// shows the linked app or what came of the attempt.
  ///
  /// [hostOverride] dials the rig's tailnet address instead of its primary
  /// [SavedServer.host] ("Connect over Tailscale"). The row's
  /// [SavedServer.scheme] is kept, so a TLS-fronted tailnet host is dialed
  /// over https.
  Future<void> _activateServer(
    SavedServer server, {
    String? hostOverride,
  }) async {
    if (_busy) return;
    // A relay row's host:port is a loopback placeholder: it connects through
    // the relay tunnel.
    if (server.isRelay) {
      await _activateRelayServer(server);
      return;
    }
    setState(() => _busy = true);
    try {
      final token = await ref
          .read(savedServersServiceProvider)
          .tokenFor(server.id);
      final linked = await ref
          .read(rigConnectionProvider)
          .connect(
            DiscoveredServer(
              name: server.displayName,
              host: hostOverride ?? server.host,
              webPort: server.port,
              mode: 'headless',
              scheme: server.scheme,
              authToken: token,
              authRequired: token != null,
              pairingSupported: true,
              fingerprint: server.pinnedFingerprint,
            ),
            savedServerId: server.id,
          );
      if (linked) ref.invalidate(_savedServersListProvider);
      if (!mounted) return;
      if (widget.onServerSelected != null) {
        widget.onServerSelected!(context, server);
      } else {
        Navigator.of(context).pop();
      }
    } on BackendTransitionSupersededException {
      return;
    } catch (e) {
      if (!mounted) return;
      _showSnack(
        context.l10n.text(
          'savedServersOpenError',
          params: {'name': server.displayName, 'error': userFacingError(e)},
        ),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Reconnect a saved relay row through the connect flow, which opens the
  /// tunnel and swaps the backend; the screen then pops back to the dashboard
  /// (as the direct-connect [onServerSelected] does).
  Future<void> _activateRelayServer(SavedServer server) async {
    setState(() => _busy = true);
    try {
      // The relay row's appliance bearer is in secure storage, so the
      // appliance behind the relay is not paired again every session.
      final token = await ref
          .read(savedServersServiceProvider)
          .tokenFor(server.id);
      await ref
          .read(rigConnectionProvider)
          .connectViaRelay(
            relayUrl: server.relayUrl!,
            applianceId: server.relayApplianceId!,
            allowInsecureTls: server.relayAllowInsecureTls,
            presetAuthToken: token,
            savedServerDisplayName: server.displayName,
          );
      if (!mounted) return;
      // The shell stamps lastConnectedAt + secure-storage token via
      // upsertRelay; refresh the list so the row floats to the top.
      ref.invalidate(_savedServersListProvider);
      if (widget.onServerSelected != null) {
        widget.onServerSelected!(context, server);
      } else {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack(
        context.l10n.text(
          'savedServersOpenError',
          params: {'name': server.displayName, 'error': userFacingError(e)},
        ),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleAddServer() async {
    if (widget.onAddServer == null) {
      _showSnack(context.l10n.text('savedServersAddDisabled'), isError: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final added = await widget.onAddServer!(context);
      if (!mounted) return;
      if (added != null) {
        ref.invalidate(_savedServersListProvider);
        _showSnack(
          context.l10n.text(
            'savedServersAdded',
            params: {'name': added.displayName},
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack(
        context.l10n.text(
          'savedServersAddError',
          params: {'error': userFacingError(e)},
        ),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showRowMenu(SavedServer server) async {
    final colors = SkotiqColors.of(context);
    final l10n = context.l10n;
    final action = await showModalBottomSheet<_RowMenuAction>(
      context: context,
      backgroundColor: colors.surface,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        // Offer a one-tap "connect over Tailscale" only when the rig has a
        // distinct tailnet path (a dual-homed rig whose primary host is the
        // LAN address). When the primary host is already the tailnet host
        // the normal row tap already does the right thing, so we omit it.
        final remoteHost = server.preferredRemoteHost;
        final showConnectTailscale =
            remoteHost != null && remoteHost != server.host;
        final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.85;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                SkotiqTokens.spaceLg,
                0,
                SkotiqTokens.spaceLg,
                SkotiqTokens.spaceLg,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (showConnectTailscale)
                        _ServerSheetActionRow(
                          icon: LucideIcons.radioTower,
                          iconColor: colors.primary,
                          label: l10n.text('tailscaleConnect'),
                          subtitle: remoteHost,
                          onTap: () => Navigator.of(
                            sheetContext,
                          ).pop(_RowMenuAction.connectTailscale),
                        ),
                      _ServerSheetActionRow(
                        icon: LucideIcons.edit,
                        iconColor: colors.textSecondary,
                        label: l10n.text('savedServersRename'),
                        onTap: () => Navigator.of(
                          sheetContext,
                        ).pop(_RowMenuAction.rename),
                      ),
                      _ServerSheetActionRow(
                        icon: LucideIcons.fileText,
                        iconColor: colors.textSecondary,
                        label: l10n.text('savedServersEditNotes'),
                        onTap: () => Navigator.of(
                          sheetContext,
                        ).pop(_RowMenuAction.notes),
                      ),
                      _ServerSheetActionRow(
                        icon: LucideIcons.radioTower,
                        iconColor: colors.textSecondary,
                        label: server.hasTailscaleHost
                            ? l10n.text('savedServersEditTailscale')
                            : l10n.text('savedServersAddTailscale'),
                        subtitle: server.hasTailscaleHost
                            ? server.tailscaleHost!
                            : l10n.text('savedServersTailscaleSubtitle'),
                        onTap: () => Navigator.of(
                          sheetContext,
                        ).pop(_RowMenuAction.tailscaleHost),
                      ),
                      _ServerSheetActionRow(
                        icon: LucideIcons.trash,
                        iconColor: colors.error,
                        label: l10n.text('savedServersRemove'),
                        labelColor: colors.error,
                        onTap: () => Navigator.of(
                          sheetContext,
                        ).pop(_RowMenuAction.remove),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _RowMenuAction.connectTailscale:
        await _activateServer(server, hostOverride: server.preferredRemoteHost);
        break;
      case _RowMenuAction.rename:
        await _renameServer(server);
        break;
      case _RowMenuAction.notes:
        await _editNotes(server);
        break;
      case _RowMenuAction.tailscaleHost:
        await _editTailscaleHost(server);
        break;
      case _RowMenuAction.remove:
        await _confirmAndRemove(server);
        break;
    }
  }

  Future<void> _editTailscaleHost(SavedServer server) async {
    final l10n = context.l10n;
    // The dialog owns its TextEditingController for the lifetime of the route
    // (see [_EditTextDialog]); disposing here right after showDialog resolves
    // would race the dismiss animation, which still rebuilds the field.
    final raw = await showDialog<String>(
      context: context,
      builder: (_) => _EditTextDialog(
        title: l10n.text('savedServersTailscaleDialogTitle'),
        bodyText: l10n.text('savedServersTailscaleDialogBody'),
        fieldLabel: l10n.text('savedServersTailscaleHostLabel'),
        hintText: 'my-rig.tailnet.ts.net',
        autocorrect: false,
        initialValue: server.tailscaleHost ?? '',
        saveLabel: l10n.text('savedServersSave'),
        cancelLabel: l10n.text('savedServersCancel'),
      ),
    );
    if (raw == null) return;
    final result = raw.trim();
    await _persistServerChange(
      server,
      () => ref
          .read(savedServersServiceProvider)
          .setTailscaleHost(server.id, result),
      argumentErrorMessage: l10n.text('savedServersTailscaleInvalid'),
    );
  }

  Future<void> _renameServer(SavedServer server) async {
    final l10n = context.l10n;
    final raw = await showDialog<String>(
      context: context,
      builder: (_) => _EditTextDialog(
        title: l10n.text('savedServersRenameTitle'),
        fieldLabel: l10n.text('savedServersDisplayNameLabel'),
        initialValue: server.displayName,
        saveLabel: l10n.text('savedServersSave'),
        cancelLabel: l10n.text('savedServersCancel'),
      ),
    );
    if (raw == null) return;
    final newName = raw.trim();
    if (newName.isEmpty || newName == server.displayName) {
      return;
    }
    await _persistServerChange(
      server,
      () => ref.read(savedServersServiceProvider).rename(server.id, newName),
    );
  }

  Future<void> _editNotes(SavedServer server) async {
    final l10n = context.l10n;
    final updated = await showDialog<String>(
      context: context,
      builder: (_) => _EditTextDialog(
        title: l10n.text('savedServersNotesTitle'),
        fieldLabel: l10n.text('savedServersNotesLabel'),
        helperText: l10n.text('savedServersNotesHelper'),
        maxLines: 4,
        maxLength: 280,
        initialValue: server.notes,
        saveLabel: l10n.text('savedServersSave'),
        cancelLabel: l10n.text('savedServersCancel'),
      ),
    );
    if (updated == null) return;
    await _persistServerChange(
      server,
      () => ref
          .read(savedServersServiceProvider)
          .setNotes(server.id, updated.trim()),
    );
  }

  Future<void> _confirmAndRemove(SavedServer server) async {
    final l10n = context.l10n;
    final colors = SkotiqColors.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return SkotiqDialog(
          title: l10n.text(
            'savedServersRemoveTitle',
            params: {'name': server.displayName},
          ),
          icon: LucideIcons.trash2,
          width: SkotiqDialog.widthConfirm,
          actions: [
            SkotiqButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              label: l10n.text('savedServersCancel'),
              variant: ButtonVariant.ghost,
              size: ButtonSize.small,
            ),
            SkotiqButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              label: l10n.text('savedServersRemove'),
              variant: ButtonVariant.destructive,
              size: ButtonSize.small,
            ),
          ],
          child: Text(
            l10n.text('savedServersRemoveBody'),
            style: SkotiqTypography.body.copyWith(color: colors.textSecondary),
          ),
        );
      },
    );
    if (confirmed != true) return;
    final removed = await _persistServerChange(
      server,
      () => ref.read(savedServersServiceProvider).removeById(server.id),
    );
    if (removed && mounted) {
      ref.read(_reachabilityProvider.notifier).setStatus(server.id, null);
    }
  }

  Future<bool> _persistServerChange(
    SavedServer server,
    Future<void> Function() operation, {
    String? argumentErrorMessage,
  }) async {
    if (_busy || !mounted) return false;
    setState(() => _busy = true);
    try {
      await operation();
      if (!mounted) return true;
      ref.invalidate(_savedServersListProvider);
      return true;
    } catch (e) {
      if (!mounted) return false;
      final message = e is ArgumentError && argumentErrorMessage != null
          ? argumentErrorMessage
          : context.l10n.text(
              'savedServersUpdateError',
              params: {'name': server.displayName, 'error': userFacingError(e)},
            );
      _showSnack(message, isError: true);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (isError) {
      context.showErrorSnackBar(message);
    } else {
      context.showInfoSnackBar(message);
    }
  }
}

enum _RowMenuAction { connectTailscale, rename, notes, tailscaleHost, remove }

/// Single-field text-edit dialog used by the rename / notes / Tailscale-host
/// actions. It owns its [TextEditingController] so the controller is disposed
/// exactly once, when the route is torn down — i.e. AFTER the dismiss animation
/// finishes. Disposing the controller the instant `showDialog` resolves would
/// race that animation (which keeps rebuilding the field) and throw a
/// use-after-dispose. Pops the raw field text on Save and `null` on Cancel;
/// callers apply their own trimming / validation.
class _EditTextDialog extends StatefulWidget {
  final String title;
  final String? bodyText;
  final String fieldLabel;
  final String? helperText;
  final String? hintText;
  final String initialValue;
  final int maxLines;
  final int? maxLength;
  final bool autocorrect;
  final String saveLabel;
  final String cancelLabel;

  const _EditTextDialog({
    required this.title,
    required this.fieldLabel,
    required this.initialValue,
    required this.saveLabel,
    required this.cancelLabel,
    this.bodyText,
    this.helperText,
    this.hintText,
    this.maxLines = 1,
    this.maxLength,
    this.autocorrect = true,
  });

  @override
  State<_EditTextDialog> createState() => _EditTextDialogState();
}

class _EditTextDialogState extends State<_EditTextDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
      final field = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SkotiqTextField(
          controller: _controller,
          label: widget.fieldLabel,
          hint: widget.hintText,
          autofocus: true,
          autocorrect: widget.autocorrect,
          maxLines: widget.maxLines,
          inputFormatters: widget.maxLength == null
              ? null
              : [LengthLimitingTextInputFormatter(widget.maxLength)],
        ),
        if (widget.helperText != null) ...[
          const SizedBox(height: SkotiqTokens.spaceXs),
          Text(
            widget.helperText!,
            style: SkotiqTypography.caption.copyWith(
              color: colors.textSecondary,
            ),
          ),
        ],
      ],
    );
    return SkotiqDialog(
      title: widget.title,
      width: SkotiqDialog.widthConfirm,
      actions: [
        SkotiqButton(
          onPressed: () => Navigator.of(context).pop(),
          label: widget.cancelLabel,
          variant: ButtonVariant.ghost,
          size: ButtonSize.small,
        ),
        SkotiqButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          label: widget.saveLabel,
          size: ButtonSize.small,
        ),
      ],
      child: widget.bodyText == null
          ? field
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.bodyText!,
                  style: SkotiqTypography.bodySm.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: SkotiqTokens.spaceMd),
                field,
              ],
            ),
    );
  }
}

class _ServerSheetActionRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final Color? labelColor;
  final String? subtitle;
  final VoidCallback onTap;

  const _ServerSheetActionRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.onTap,
    this.labelColor,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return Material(
      color: Colors.transparent,
      borderRadius: SkotiqTokens.borderRadiusMd,
      child: InkWell(
        onTap: onTap,
        borderRadius: SkotiqTokens.borderRadiusMd,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: SkotiqTokens.minTouchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SkotiqTokens.spaceSm,
              vertical: SkotiqTokens.spaceSm,
            ),
            child: Row(
              children: [
                Icon(icon, size: SkotiqTokens.iconRail, color: iconColor),
                const SizedBox(width: SkotiqTokens.spaceMd),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: SkotiqTypography.body.copyWith(
                          color: labelColor ?? colors.textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: SkotiqTypography.caption.copyWith(
                            color: colors.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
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

class _SavedServerRow extends StatelessWidget {
  final SavedServer server;
  final bool? reachable;
  final bool busy;
  final SkotiqColors colors;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _SavedServerRow({
    required this.server,
    required this.reachable,
    required this.busy,
    required this.colors,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final dotColor = reachable == null
        ? colors.textSecondary.withValues(alpha: 0.4)
        : (reachable! ? colors.success : colors.error);
    final l10n = context.l10n;
    final dotLabel = reachable == null
        ? l10n.text('savedServersReachabilityUnknown')
        : (reachable!
              ? l10n.text('savedServersReachable')
              : l10n.text('savedServersUnreachableShort'));
    final secondary = _secondaryLine();
    return InkWell(
      onTap: busy ? null : onTap,
      onLongPress: busy ? null : onLongPress,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          SkotiqTokens.spaceLg,
          SkotiqTokens.spaceMd,
          SkotiqTokens.spaceSm,
          SkotiqTokens.spaceMd,
        ),
        child: Row(
          children: [
            Semantics(
              label: dotLabel,
              child: StatusDot(color: dotColor),
            ),
            const SizedBox(width: SkotiqTokens.spaceMd),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: SkotiqTokens.spaceSm,
                    runSpacing: SkotiqTokens.spaceXs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        server.displayName,
                        style: SkotiqTypography.sectionTitle.copyWith(
                          color: colors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      _ReachBadge(server: server, colors: colors),
                    ],
                  ),
                  const SizedBox(height: SkotiqTokens.spaceXs),
                  Text(
                    secondary,
                    style: SkotiqTypography.caption.copyWith(
                      color: colors.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (server.notes.isNotEmpty) ...[
                    const SizedBox(height: SkotiqTokens.spaceXs),
                    Text(
                      server.notes,
                      style: SkotiqTypography.caption.copyWith(
                        color: colors.textSecondary,
                        fontStyle: FontStyle.italic,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
            SkotiqIconButton(
              icon: LucideIcons.moreVertical,
              size: IconButtonSize.sm,
              tooltip: l10n.text('moreActions'),
              onPressed: busy ? null : onLongPress,
            ),
          ],
        ),
      ),
    );
  }

  String _secondaryLine() {
    // Relay rows have a synthetic loopback host:port — show the relay
    // endpoint + appliance id instead, which is what actually identifies the
    // rig the row reconnects to.
    final endpoint = server.isRelay
        ? '${server.relayUrl} · ${server.relayApplianceId}'
        : '${server.host}:${server.port}';
    final last = server.lastConnectedAt;
    if (last == null) return '$endpoint · never connected';
    return '$endpoint · ${_formatRelative(last)}';
  }

  static String _formatRelative(DateTime when) {
    final diff = DateTime.now().difference(when);
    if (diff.isNegative) return 'just now';
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    if (diff.inDays < 30) return '${(diff.inDays / 7).floor()}w ago';
    if (diff.inDays < 365) return '${(diff.inDays / 30).floor()}mo ago';
    return '${(diff.inDays / 365).floor()}y ago';
  }
}

/// Small reachability-tier chip rendered next to a saved-server's name.
///
/// Tells the operator at a glance whether the rig is on the LAN (on-site
/// only) or has a Tailscale path (reachable from anywhere). A LAN rig that
/// *also* has a tailnet host on file shows "LAN + TS" so the operator knows
/// the off-site option exists without opening the menu.
class _ReachBadge extends StatelessWidget {
  final SavedServer server;
  final SkotiqColors colors;

  const _ReachBadge({required this.server, required this.colors});

  @override
  Widget build(BuildContext context) {
    final (label, tone, icon) = _descriptor();
    return SkotiqChip(label: label, icon: icon, tone: tone);
  }

  (String, ChipTone, IconData) _descriptor() {
    // A relay entry is reached through the self-hosted tunnel, not a direct
    // LAN/Tailscale dial — surface that first so the operator knows the row
    // reconnects via the relay rather than probing a (synthetic) host:port.
    if (server.isRelay) {
      return ('RELAY', ChipTone.info, LucideIcons.globe);
    }
    if (server.isPrimaryTailscale) {
      return ('TAILSCALE', ChipTone.info, LucideIcons.radioTower);
    }
    if (server.hasTailscaleHost) {
      // Dual-homed: paired over LAN but a tailnet path is available.
      return ('LAN + TS', ChipTone.primary, LucideIcons.radioTower);
    }
    switch (server.hostTier) {
      case HostReachabilityTier.lan:
        return ('LAN', ChipTone.neutral, LucideIcons.wifi);
      case HostReachabilityTier.loopback:
        return ('LOCAL', ChipTone.neutral, LucideIcons.monitor);
      case HostReachabilityTier.tailscale:
        return ('TAILSCALE', ChipTone.info, LucideIcons.radioTower);
      case HostReachabilityTier.public:
      case HostReachabilityTier.invalid:
        // A saved host that no longer classifies as private (e.g. a
        // hand-edited blob) — surface it rather than hide it.
        return ('?', ChipTone.warning, LucideIcons.helpCircle);
    }
  }
}
