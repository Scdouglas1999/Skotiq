import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// Relay-connect dialog. Owns its text controllers for the lifetime of the
/// route so they are disposed exactly once, when the route is torn down —
/// after the dismiss animation. Pops a `(relayUrl, applianceId,
/// allowInsecure)` record on Connect, or `null` on Cancel; the caller trims and
/// validates the fields. (The relay URL / appliance id are read at pop time,
/// before the controllers are disposed.)
class RelayConnectDialog extends StatefulWidget {
  final String initialRelayUrl;
  final String initialApplianceId;
  final bool initialAllowInsecure;

  const RelayConnectDialog({
    super.key,
    required this.initialRelayUrl,
    required this.initialApplianceId,
    required this.initialAllowInsecure,
  });

  @override
  State<RelayConnectDialog> createState() => _RelayConnectDialogState();
}

class _RelayConnectDialogState extends State<RelayConnectDialog> {
  late final TextEditingController _relayController = TextEditingController(
    text: widget.initialRelayUrl,
  );
  late final TextEditingController _idController = TextEditingController(
    text: widget.initialApplianceId,
  );
  late bool _allowInsecure = widget.initialAllowInsecure;

  @override
  void dispose() {
    _relayController.dispose();
    _idController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = SkotiqColors.of(context);
    final mq = MediaQuery.of(context);
    final availableHeight = mq.size.height - mq.viewInsets.vertical;
    // In extreme landscape-plus-keyboard height (< 260 dp), collapse the prose
    // paragraph so both fields stay visible without hiding the title or TLS
    // switch.
    final hideProse = mq.viewInsets.bottom > 0 && availableHeight < 260;

    final urlField = SkotiqTextField(
      key: const ValueKey('relay-url-field'),
      controller: _relayController,
      label: l10n.text('mobileRelayUrl'),
      hint: 'wss://relay.example.com',
      prefixIcon: LucideIcons.globe,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.url,
    );
    final idField = SkotiqTextField(
      key: const ValueKey('relay-appliance-id-field'),
      controller: _idController,
      label: l10n.text('mobileApplianceId'),
      hint: 'xxxx-xxxx-xxxx',
      prefixIcon: LucideIcons.cpu,
      autocorrect: false,
      enableSuggestions: false,
    );
    final sideBySide = mq.size.width >= 520;

    return SkotiqDialog(
      title: l10n.text('relayConnect'),
      icon: LucideIcons.globe,
      width: SkotiqDialog.widthConfirm,
      actions: [
        SkotiqButton(
          onPressed: () => Navigator.of(context).pop(),
          label: l10n.text('cancel'),
          variant: ButtonVariant.ghost,
          size: ButtonSize.small,
        ),
        SkotiqButton(
          onPressed: () => Navigator.of(context).pop((
            relayUrl: _relayController.text,
            applianceId: _idController.text,
            allowInsecure: _allowInsecure,
          )),
          label: l10n.text('connect'),
          size: ButtonSize.small,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Offstage(
            offstage: hideProse,
            child: Padding(
              padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceMd),
              child: Text(
                l10n.text('mobileRelayDialogBody'),
                style: SkotiqTypography.bodySm.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
          ),
          if (sideBySide)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: urlField),
                const SizedBox(width: SkotiqTokens.spaceMd),
                Expanded(child: idField),
              ],
            )
          else ...[
            urlField,
            const SizedBox(height: SkotiqTokens.spaceMd),
            idField,
          ],
          const SizedBox(height: SkotiqTokens.spaceMd),
          SkotiqSwitchRow(
            label: l10n.text('mobileRelayTrustSelfSigned'),
            value: _allowInsecure,
            onChanged: (v) => setState(() => _allowInsecure = v),
          ),
        ],
      ),
    );
  }
}
