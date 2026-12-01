import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// The machine a part of a Settings page acts on, where a page holds the same
/// thing for both: this app's own, and the linked imaging computer's.
enum SettingsMachine { here, imagingComputer }

/// This machine as a sentence names it: "this computer", or "this device" in
/// the phone and tablet app.
String thisMachineName() =>
    DeviceTraits.current.touchOs ? 'this device' : 'this computer';

/// The heading over one machine's part of a page: "On this computer", or "On
/// the imaging computer (host)" with the linked host's address.
class MachineSectionHeader extends ConsumerWidget {
  const MachineSectionHeader(this.machine, {super.key, this.note});

  final SettingsMachine machine;

  /// What this machine's copy is used for, under the heading.
  final String? note;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = SkotiqColors.of(context);
    final host = ref.watch(linkedHostLinkProvider)?.serverHost;
    final title = switch (machine) {
      SettingsMachine.here => 'On ${thisMachineName()}',
      SettingsMachine.imagingComputer => host == null
          ? 'On the imaging computer'
          : 'On the imaging computer ($host)',
    };
    final icon = switch (machine) {
      SettingsMachine.here => DeviceTraits.current.touchOs
          ? LucideIcons.smartphone
          : LucideIcons.monitor,
      SettingsMachine.imagingComputer => LucideIcons.server,
    };
    return Semantics(
      header: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: colors.textSecondary),
              const SizedBox(width: SkotiqTokens.spaceSm),
              Expanded(
                child: Text(
                  title,
                  style: SkotiqTypography.sectionTitle.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          if (note != null) ...[
            const SizedBox(height: SkotiqTokens.spaceXs),
            Text(
              note!,
              style: SkotiqTypography.bodySm.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: SkotiqTokens.spaceMd),
        ],
      ),
    );
  }
}
