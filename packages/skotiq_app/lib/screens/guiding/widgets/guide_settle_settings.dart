import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../widgets/help/field_help_copy.dart';
import '../../../widgets/help/field_help_label.dart';
import '../../settings/widgets/settings_widgets.dart';

typedef _Field<T> = SettingField<SequencerDefaults, T>;

SequencerDefaultsNotifier _defaults(WidgetRef ref) =>
    ref.read(sequencerDefaultsProvider.notifier);

// The bounds are those of a Dither and a Start Guiding step, which edit the
// same stored values.
final _ditherAmount = _Field<double>(
  label: 'Dither amount',
  read: (s) => s.ditherPixels,
  write: (ref, v) => _defaults(ref).updateDitherDefaults(pixels: v),
  codec: NumberCodec(
    min: NodeFieldLimits.ditherPixels.min,
    max: NodeFieldLimits.ditherPixels.max,
    decimals: 1,
    unit: 'px',
  ),
);

final _ditherRaOnly = _Field<bool>(
  label: 'Dither in RA only',
  read: (s) => s.ditherRaOnly,
  write: (ref, v) => _defaults(ref).updateDitherDefaults(raOnly: v),
);

final _settleThreshold = _Field<double>(
  label: 'Settle threshold',
  read: (s) => s.ditherSettlePixels,
  write: (ref, v) => _defaults(ref).updateDitherDefaults(settlePixels: v),
  codec: NumberCodec(
    min: NodeFieldLimits.settlePixels.min,
    max: NodeFieldLimits.settlePixels.max,
    decimals: 1,
    unit: 'px',
  ),
);

final _settleTime = _Field<double>(
  label: 'Settle time',
  read: (s) => s.ditherSettleTime,
  write: (ref, v) => _defaults(ref).updateDitherDefaults(settleTime: v),
  codec: NumberCodec(
    min: NodeFieldLimits.settleSecs.min,
    max: NodeFieldLimits.settleSecs.max,
    unit: 's',
  ),
);

final _settleTimeout = _Field<double>(
  label: 'Settle timeout',
  read: (s) => s.ditherSettleTimeout,
  write: (ref, v) => _defaults(ref).updateDitherDefaults(settleTimeout: v),
  codec: NumberCodec(
    min: NodeFieldLimits.settleTimeoutSecs.min,
    max: NodeFieldLimits.settleTimeoutSecs.max,
    unit: 's',
  ),
);

/// The dither and settle every dither, start of guiding and run uses
/// ([GuideSettle]): how far a dither moves the star, and when guiding counts
/// as settled. Shown on the Guiding screen and in Imaging's guiding panel;
/// a sequence's Dither and Start Guiding steps edit the same values.
class GuideSettleSettings extends ConsumerWidget {
  const GuideSettleSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final defaults = ref.watch(sequencerDefaultsProvider);
    Widget row<T>(String key, SettingField<SequencerDefaults, T> field,
        {FieldHelpId? helpId, double width = 88}) {
      final help = helpId == null ? null : helpFor(helpId);
      return _SettleRow(
        key: ValueKey('guide-settle-$key'),
        label: field.label,
        help: help,
        child: SettingsField<SequencerDefaults, T>(
          field: field,
          state: defaults,
          width: width,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row('dither-amount', _ditherAmount, helpId: FieldHelpId.ditherAmount),
        row('dither-ra-only', _ditherRaOnly),
        row('threshold', _settleThreshold, helpId: FieldHelpId.settleThreshold),
        row('time', _settleTime, helpId: FieldHelpId.settleTime),
        row('timeout', _settleTimeout),
      ],
    );
  }
}

class _SettleRow extends StatelessWidget {
  const _SettleRow({
    super.key,
    required this.label,
    this.help,
    required this.child,
  });

  final String label;
  final FieldHelpCopy? help;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final style = SkotiqTypography.bodySm.copyWith(color: colors.textSecondary);
    final help = this.help;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceXs),
      child: Row(
        children: [
          Expanded(
            child: help == null
                ? Text(label, style: style)
                : FieldHelpLabel(
                    label: label,
                    helpTitle: help.title,
                    helpBody: help.body,
                  ),
          ),
          const SizedBox(width: SkotiqTokens.spaceSm),
          child,
        ],
      ),
    );
  }
}
