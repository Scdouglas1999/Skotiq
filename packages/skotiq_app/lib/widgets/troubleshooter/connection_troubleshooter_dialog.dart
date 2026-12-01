import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// The connection troubleshooter for a failure: the caught error, or the
/// message a device reported. True when the user asked to retry.
///
/// [statesReason] puts what the device said above the steps.
Future<bool> showConnectFailureHelp(
  BuildContext context, {
  required DeviceType deviceType,
  required DriverType driverType,
  required Object? failure,
  required bool statesReason,
}) =>
    ConnectionTroubleshooterDialog.show(
      context,
      deviceType: deviceType,
      driverType: driverType,
      rawError: failure?.toString(),
      reason: statesReason && failure != null
          ? connectFailureReason(failure)
          : null,
    );

/// A first-light-friendly dialog that turns a hostile raw driver error into a
/// plain-language explanation plus an ordered, hardware-aware remediation
/// playbook.
///
/// The raw driver string is never thrown away: it is carried through verbatim
/// and surfaced in a collapsible "Technical details" section, so an advanced
/// user or support can read the exact message while a first-time imager is
/// guided by the friendly copy above it.
///
/// Use the static [show] entry point. It resolves to `true` when the user asked
/// to retry the connection, and `false` (or `null` on barrier dismiss) when the
/// user closed the dialog without retrying — letting the caller re-attempt the
/// connection without re-deriving anything.
class ConnectionTroubleshooterDialog extends StatefulWidget {
  /// The device whose connection failed (drives device-specific copy/steps).
  final DeviceType deviceType;

  /// The driver protocol that was in use (ASCOM / Alpaca / INDI / native /
  /// simulator) — drives protocol-specific remediation branches.
  final DriverType driverType;

  /// The raw driver error string, carried through verbatim. `null` when the
  /// caller had no error text (e.g. an empty discovery result).
  final String? rawError;

  /// What the device or its driver said went wrong, in its own words, when it
  /// said anything. Shown above the steps: it is often the whole answer.
  final String? reason;

  const ConnectionTroubleshooterDialog({
    super.key,
    required this.deviceType,
    required this.driverType,
    this.rawError,
    this.reason,
  });

  /// Shows the troubleshooter dialog and resolves to `true` if the user chose
  /// to retry the connection, otherwise `false`.
  static Future<bool> show(
    BuildContext context, {
    required DeviceType deviceType,
    required DriverType driverType,
    String? rawError,
    String? reason,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (_) => ConnectionTroubleshooterDialog(
        deviceType: deviceType,
        driverType: driverType,
        rawError: rawError,
        reason: reason,
      ),
    );
    return result ?? false;
  }

  @override
  State<ConnectionTroubleshooterDialog> createState() =>
      _ConnectionTroubleshooterDialogState();
}

class _ConnectionTroubleshooterDialogState
    extends State<ConnectionTroubleshooterDialog> {
  late final ConnectionDiagnosis _diagnosis;
  bool _showTechnicalDetails = false;

  @override
  void initState() {
    super.initState();
    _diagnosis = diagnoseConnectionFailure(
      deviceType: widget.deviceType,
      driverType: widget.driverType,
      rawError: widget.rawError,
    );
  }

  /// Maps the diagnostic category to an alert severity. A configuration problem
  /// is informational (the link is up, just mis-set); everything else is a
  /// warning the user must act on.
  BannerTone get _severity {
    switch (_diagnosis.category) {
      case DiagnosticCategory.configuration:
        return BannerTone.info;
      case DiagnosticCategory.usb:
      case DiagnosticCategory.driver:
      case DiagnosticCategory.permission:
      case DiagnosticCategory.network:
      case DiagnosticCategory.unknown:
        return BannerTone.warning;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final rawError = _diagnosis.rawError;

    return SkotiqDialog(
      title: 'Connection help',
      icon: LucideIcons.wrench,
      width: 640,
      actions: [
        SkotiqButton(
          label: 'Close',
          variant: ButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        SkotiqButton(
          label: 'Retry connection',
          icon: LucideIcons.refreshCw,
          variant: ButtonVariant.primary,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Severity-styled header: the headline as the alert title and the
          // plain-language explanation as the message body.
          SkotiqBanner(
            title: _diagnosis.headline,
            message: _diagnosis.plainLanguage,
            tone: _severity,
          ),
          if (widget.reason case final reason?
              when reason.trim().isNotEmpty) ...[
            const SizedBox(height: SkotiqTokens.spaceLg),
            Text(
              'The ${widget.deviceType.noun} reported',
              style: SkotiqTypography.eyebrow.copyWith(color: colors.textMuted),
            ),
            const SizedBox(height: SkotiqTokens.spaceXs),
            SelectableText(
              reason,
              style: SkotiqTypography.body.copyWith(color: colors.textPrimary),
            ),
          ],
          const SizedBox(height: SkotiqTokens.spaceXl),

          Text(
            'Try these steps',
            style: SkotiqTypography.h5.copyWith(color: colors.textPrimary),
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
          for (var i = 0; i < _diagnosis.steps.length; i++) ...[
            if (i > 0) const SizedBox(height: SkotiqTokens.spaceLg),
            _RemediationStepRow(
              number: i + 1,
              step: _diagnosis.steps[i],
              colors: colors,
            ),
          ],

          // Collapsible technical-details section. The raw driver string is
          // available but quiet — present for the curious, not shouting at a
          // first-timer.
          if (rawError != null && rawError.trim().isNotEmpty) ...[
            const SizedBox(height: SkotiqTokens.spaceXl),
            _TechnicalDetails(
              rawError: rawError,
              expanded: _showTechnicalDetails,
              onToggle: () => setState(
                () => _showTechnicalDetails = !_showTechnicalDetails,
              ),
              colors: colors,
            ),
          ],
        ],
      ),
    );
  }
}

/// A single numbered remediation row: a circular badge with the step number,
/// the imperative instruction in [SkotiqTypography.bodyMedium], and the
/// optional supporting detail in [SkotiqTypography.caption] (muted).
///
/// Mirrors the equipment screen's `_SetupStep` badge styling
/// ([SkotiqDecorations.kpiBadge] on a circle) so the playbook reads as part
/// of the same design language.
class _RemediationStepRow extends StatelessWidget {
  final int number;
  final RemediationStep step;
  final SkotiqColors colors;

  const _RemediationStepRow({
    required this.number,
    required this.step,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    final detail = step.detail;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: SkotiqDecorations.kpiBadge(
            colors.primary,
            shape: BoxShape.circle,
          ),
          child: Center(
            child: Text(
              '$number',
              style: SkotiqTypography.labelSm.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        const SizedBox(width: SkotiqTokens.spaceMd),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                step.instruction,
                style: SkotiqTypography.bodyMedium.copyWith(
                  color: colors.textPrimary,
                ),
              ),
              if (detail != null) ...[
                const SizedBox(height: SkotiqTokens.spaceXs),
                Text(
                  detail,
                  style: SkotiqTypography.caption.copyWith(
                    color: colors.textMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// A collapsible "Technical details" section showing the raw driver error in a
/// monospace block on a [SkotiqColors.surface] fill. Collapsed by default
/// so the friendly copy leads; the raw string is one tap away.
class _TechnicalDetails extends StatelessWidget {
  final String rawError;
  final bool expanded;
  final VoidCallback onToggle;
  final SkotiqColors colors;

  const _TechnicalDetails({
    required this.rawError,
    required this.expanded,
    required this.onToggle,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: SkotiqTokens.borderRadiusMd,
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The tap lived on a bare gesture wrapper, which publishes an action
          // and no role, so assistive tech read a live control as an inert
          // disabled panel. The flags are only published when given.
          Semantics(
              button: true,
              enabled: true,
              expanded: expanded,
              child: InkWell(
                onTap: onToggle,
                borderRadius: expanded
                    ? const BorderRadius.vertical(
                        top: Radius.circular(SkotiqTokens.radiusMd),
                      )
                    : SkotiqTokens.borderRadiusMd,
                child: Padding(
                  padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.terminal,
                        size: SkotiqTokens.iconSm,
                        color: colors.textMuted,
                      ),
                      const SizedBox(width: SkotiqTokens.spaceSm),
                      Expanded(
                        child: Text(
                          'Technical details',
                          style: SkotiqTypography.label.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                      Icon(
                        expanded
                            ? LucideIcons.chevronUp
                            : LucideIcons.chevronDown,
                        size: SkotiqTokens.iconSm,
                        color: colors.textMuted,
                      ),
                    ],
                  ),
                ),
              )),
          if (expanded)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(
                SkotiqTokens.spaceMd,
                0,
                SkotiqTokens.spaceMd,
                SkotiqTokens.spaceMd,
              ),
              child: SelectableText(
                rawError,
                style: SkotiqTypography.monoSm.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
