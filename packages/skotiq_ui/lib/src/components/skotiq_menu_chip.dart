import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'package:skotiq_design/skotiq_design.dart';
import '../utils/touch_target.dart';
import 'skotiq_chip.dart';
import 'skotiq_menu.dart';

/// A [SkotiqFilterChip] that opens a menu of [entries] below itself and
/// reports the value picked.
///
/// The chip's label is the caller's ("Sort: score"), so it can name the field
/// and the value together.
class SkotiqMenuChip<T> extends StatelessWidget {
  const SkotiqMenuChip({
    super.key,
    required this.label,
    required this.entries,
    required this.onSelected,
    this.icon,
    this.name,
    this.roomy = false,
  });

  final String label;
  final List<SkotiqMenuEntry<T>> entries;

  /// Called with the picked value. Null disables the chip.
  final ValueChanged<T>? onSelected;

  final IconData? icon;

  /// What the control is ("Sort order"), read before [label] by a screen
  /// reader, which cannot see the menu it opens.
  final String? name;

  /// Gives the chip a [SkotiqTokens.minTouchTarget] hit area whatever the
  /// platform, for a phone-width layout. Touch platforms always get it.
  final bool roomy;

  @override
  Widget build(BuildContext context) {
    final select = onSelected;
    return Builder(
      builder: (anchor) {
        Future<void> open() async {
          final picked = await showSkotiqMenu<T>(anchor, entries);
          if (picked != null) select!(picked.$1);
        }

        final chip = SkotiqFilterChip(
          label: label,
          icon: icon,
          trailingIcon: LucideIcons.chevronDown,
          onTap: select == null ? null : open,
        );
        final sized = roomy || SkotiqTouchTarget.isTouch(context)
            ? GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: select == null ? null : open,
                child: SizedBox(
                  height: SkotiqTokens.minTouchTarget,
                  child: Center(
                    widthFactor: 1,
                    child: IgnorePointer(child: chip),
                  ),
                ),
              )
            : chip;
        return Semantics(
          container: true,
          button: true,
          enabled: select != null,
          label: name == null ? label : '$name: $label',
          onTap: select == null ? null : open,
          child: ExcludeSemantics(child: sized),
        );
      },
    );
  }
}
