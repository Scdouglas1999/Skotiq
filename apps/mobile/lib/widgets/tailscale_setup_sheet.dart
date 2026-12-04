// Mobile Companion — Internet Reachability via Tailscale.
//
// Guided "connect over Tailscale" bottom sheet. This is the primary
// onboarding path for an off-site operator: the phone is NOT on the
// observatory LAN, so UDP broadcast and mDNS discovery find nothing
// (Tailscale has no broadcast domain). Instead the operator reaches the
// rig over the tailnet by its MagicDNS name (`my-rig.tailnet.ts.net`) or
// its `100.x.y.z` tailnet IP.
//
// What this sheet does:
//   1. Explains, in three short steps, how to bring the phone onto the
//      same tailnet (install Tailscale, sign in, read the rig's MagicDNS
//      name from the desktop's Remote Access settings).
//   2. Collects the tailnet host (MagicDNS name or 100.x address), port,
//      transport scheme (http/https), and an optional access token.
//   3. Validates the host fail-closed via [SavedServer.isTailscaleEndpoint]
//      so a public address can never be entered here, then returns a
//      [TailscaleSetupResult] for the caller to actually connect + persist.
//
// It does not connect itself: the caller's connect path owns pairing, the
// compatibility check and saving the server, and a second one here would
// fork that logic. The sheet collects and validates a target and hands it
// back.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_remote_protocol/wire.dart' show kDefaultHeadlessPort;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../services/saved_servers_service.dart';

/// The validated target the operator entered in [TailscaleSetupSheet].
///
/// Immutable; the caller turns this into a `DiscoveredServer` and runs it
/// through the standard connect path.
@immutable
class TailscaleSetupResult {
  /// Tailnet host: a MagicDNS `*.ts.net` name or a `100.x.y.z` /
  /// `fd7a:115c::…` literal. Guaranteed to pass
  /// [SavedServer.isTailscaleEndpoint].
  final String host;

  /// Headless API port. Defaults to 8080 in the form.
  final int port;

  /// Transport scheme — `'http'` or `'https'`. A TLS-fronted tailnet host
  /// answers only on `https`.
  final String scheme;

  /// Optional bearer token pasted by the operator. `null`/empty means the
  /// caller should fall back to the interactive pairing-code flow.
  final String? authToken;

  const TailscaleSetupResult({
    required this.host,
    required this.port,
    required this.scheme,
    this.authToken,
  });
}

/// Bottom sheet that guides an off-site operator through a Tailscale
/// connect. Returns a [TailscaleSetupResult] when the operator taps
/// "Connect", or `null` when they dismiss it.
class TailscaleSetupSheet extends StatefulWidget {
  /// Pre-fills the host field — e.g. a saved rig's recorded tailnet host,
  /// or a host the caller already knows.
  final String? initialHost;

  /// Pre-fills the port field. Defaults to 8080 when null.
  final int? initialPort;

  /// Pre-selects the scheme toggle. Defaults to `'http'` when null.
  final String? initialScheme;

  const TailscaleSetupSheet({
    super.key,
    this.initialHost,
    this.initialPort,
    this.initialScheme,
  });

  /// Convenience launcher mirroring the rest of the mobile sheet helpers.
  /// Presents the sheet modally (scrollable, dim barrier) and resolves to
  /// the operator's [TailscaleSetupResult] or `null`.
  static Future<TailscaleSetupResult?> show(
    BuildContext context, {
    String? initialHost,
    int? initialPort,
    String? initialScheme,
  }) {
    return showAdaptiveModal<TailscaleSetupResult>(
      context: context,
      builder: (sheetContext) => TailscaleSetupSheet(
        initialHost: initialHost,
        initialPort: initialPort,
        initialScheme: initialScheme,
      ),
    );
  }

  @override
  State<TailscaleSetupSheet> createState() => _TailscaleSetupSheetState();
}

class _TailscaleSetupSheetState extends State<TailscaleSetupSheet> {
  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  late final TextEditingController _tokenController;
  String _scheme = 'http';
  bool _tokenVisible = false;
  String? _hostError;
  String? _portError;

  @override
  void initState() {
    super.initState();
    _hostController = TextEditingController(text: widget.initialHost ?? '');
    _portController = TextEditingController(
      text: (widget.initialPort ?? kDefaultHeadlessPort).toString(),
    );
    _tokenController = TextEditingController();
    final initialScheme = widget.initialScheme?.toLowerCase();
    _scheme = initialScheme == 'https' ? 'https' : 'http';
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  /// Validate the form fail-closed and pop a [TailscaleSetupResult] on
  /// success. Errors are surfaced inline (host/port) rather than silently
  /// coerced.
  void _submit() {
    final l10n = context.l10n;
    final host = _hostController.text.trim();
    final portText = _portController.text.trim();
    var hostError = host.isEmpty ? l10n.text('tailscaleHostEmptyError') : null;
    if (hostError == null && !SavedServer.isTailscaleEndpoint(host)) {
      hostError = l10n.text('tailscaleHostInvalidError');
    }
    int? port = int.tryParse(portText);
    final portError = (port == null || port <= 0 || port > 65535)
        ? l10n.text('tailscalePortRangeError')
        : null;
    if (hostError != null || portError != null) {
      setState(() {
        _hostError = hostError;
        _portError = portError;
      });
      return;
    }
    final token = _tokenController.text.trim();
    Navigator.of(context).pop(
      TailscaleSetupResult(
        host: host,
        port: port!,
        scheme: _scheme,
        authToken: token.isEmpty ? null : token,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.88;

    return SafeArea(
      top: false,
      child: Padding(
        // Lift the sheet above the keyboard so the token field stays visible.
        padding: EdgeInsets.only(bottom: viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: 520),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              SkotiqTokens.spaceXl,
              SkotiqTokens.spaceSm,
              SkotiqTokens.spaceXl,
              SkotiqTokens.spaceLg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(colors),
                const SizedBox(height: SkotiqTokens.spaceLg),
                _buildSteps(colors),
                const SizedBox(height: SkotiqTokens.spaceLg),
                _buildForm(colors),
                const SizedBox(height: SkotiqTokens.spaceXl),
                _buildActions(colors),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(SkotiqColors colors) {
    final l10n = context.l10n;
    return Row(
      children: [
        Container(
          padding: SkotiqTokens.paddingSm,
          decoration: SkotiqDecorations.iconChip(colors.accent),
          child: Icon(
            LucideIcons.radioTower,
            size: SkotiqTokens.iconMd,
            color: colors.accent,
          ),
        ),
        const SizedBox(width: SkotiqTokens.spaceMd),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.text('tailscaleConnect'),
                style: SkotiqTypography.sectionTitle.copyWith(
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: SkotiqTokens.spaceXs),
              Text(
                l10n.text('tailscaleConnectSubtitle'),
                style: SkotiqTypography.bodySm.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        SkotiqIconButton(
          icon: LucideIcons.x,
          size: IconButtonSize.sm,
          tooltip: l10n.text('tailscaleClose'),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  Widget _buildSteps(SkotiqColors colors) {
    final l10n = context.l10n;
    return SectionWell(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SetupStep(
            index: 1,
            icon: LucideIcons.smartphone,
            title: l10n.text('tailscaleStep1Title'),
            body: l10n.text('tailscaleStep1Body'),
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
          _SetupStep(
            index: 2,
            icon: LucideIcons.monitorSmartphone,
            title: l10n.text('tailscaleStep2Title'),
            body: l10n.text('tailscaleStep2Body'),
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
          _SetupStep(
            index: 3,
            icon: LucideIcons.link,
            title: l10n.text('tailscaleStep3Title'),
            body: l10n.text('tailscaleStep3Body'),
          ),
        ],
      ),
    );
  }

  Widget _buildForm(SkotiqColors colors) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.text('tailscaleAddressLabel'),
          style: SkotiqTypography.label.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: SkotiqTokens.spaceXs),
        SkotiqTextField(
          controller: _hostController,
          hint: l10n.text('tailscaleAddressHint'),
          prefixIcon: LucideIcons.globe2,
          errorText: _hostError,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (_) {
            if (_hostError != null) setState(() => _hostError = null);
          },
        ),
        const SizedBox(height: SkotiqTokens.spaceMd),
        LayoutBuilder(
          builder: (ctx, constraints) {
            final portColumn = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.text('tailscalePortLabel'),
                  style: SkotiqTypography.label.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: SkotiqTokens.spaceXs),
                SkotiqTextField(
                  controller: _portController,
                  hint: '8080',
                  prefixIcon: LucideIcons.hash,
                  errorText: _portError,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onChanged: (_) {
                    if (_portError != null) setState(() => _portError = null);
                  },
                ),
              ],
            );
            final transportColumn = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.text('tailscaleTransportLabel'),
                  style: SkotiqTypography.label.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: SkotiqTokens.spaceXs),
                SegmentedControl(
                  segments: const ['HTTP', 'HTTPS'],
                  selectedIndex: _scheme == 'https' ? 1 : 0,
                  onSelected: (index) =>
                      setState(() => _scheme = index == 1 ? 'https' : 'http'),
                ),
              ],
            );
            final textScale = MediaQuery.textScalerOf(ctx).scale(1.0);
            if (constraints.maxWidth < 300 || textScale >= 1.35) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  portColumn,
                  const SizedBox(height: SkotiqTokens.spaceMd),
                  transportColumn,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 120, child: portColumn),
                const SizedBox(width: SkotiqTokens.spaceMd),
                Expanded(child: transportColumn),
              ],
            );
          },
        ),
        const SizedBox(height: SkotiqTokens.spaceMd),
        Text(
          l10n.text('tailscaleTokenLabel'),
          style: SkotiqTypography.label.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: SkotiqTokens.spaceXs),
        SkotiqTextField(
          controller: _tokenController,
          hint: l10n.text('tailscaleTokenHint'),
          prefixIcon: LucideIcons.key,
          obscureText: !_tokenVisible,
          autocorrect: false,
          enableSuggestions: false,
          suffixWidget: SkotiqIconButton(
            icon: _tokenVisible ? LucideIcons.eyeOff : LucideIcons.eye,
            size: IconButtonSize.sm,
            tooltip: _tokenVisible
                ? l10n.text('tailscaleHideToken')
                : l10n.text('tailscaleShowToken'),
            onPressed: () => setState(() => _tokenVisible = !_tokenVisible),
          ),
        ),
      ],
    );
  }

  Widget _buildActions(SkotiqColors colors) {
    final l10n = context.l10n;
    return Row(
      children: [
        Expanded(
          child: SkotiqButton(
            label: l10n.text('savedServersCancel'),
            variant: ButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ),
        const SizedBox(width: SkotiqTokens.spaceMd),
        Expanded(
          child: SkotiqButton(
            label: l10n.text('tailscaleConnectAction'),
            icon: LucideIcons.radioTower,
            onPressed: _submit,
          ),
        ),
      ],
    );
  }
}

/// One numbered step in the "how to" block.
class _SetupStep extends StatelessWidget {
  final int index;
  final IconData icon;
  final String title;
  final String body;

  const _SetupStep({
    required this.index,
    required this.icon,
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: SkotiqDecorations.tintedBadge(colors.accent),
          child: Text(
            '$index',
            style: SkotiqTypography.labelSm.copyWith(
              color: colors.accent,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: SkotiqTokens.spaceMd),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    icon,
                    size: SkotiqTokens.iconSm,
                    color: colors.textSecondary,
                  ),
                  const SizedBox(width: SkotiqTokens.spaceSm),
                  Expanded(
                    child: Text(
                      title,
                      style: SkotiqTypography.bodyMedium.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                body,
                style: SkotiqTypography.bodySm.copyWith(
                  color: colors.textSecondary,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
