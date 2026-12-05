import 'package:flutter/widgets.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// One transport control of a live run (pause or resume, stop, skip) on the
/// compact run surfaces: the phone Sequencer's plan row and the shell's mini
/// bar. Both draw the same [SkotiqIconButton], which grows its hit box to the
/// touch minimum on touch platforms.
class RunTransportButton extends StatelessWidget {
  const RunTransportButton({
    super.key,
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;

  /// What the button does; the tooltip and the accessible name.
  final String label;

  final bool enabled;

  final VoidCallback onPressed;

  /// The run is going and this button would interrupt it: the glyph takes
  /// the success color.
  final bool active;

  @override
  Widget build(BuildContext context) {
    return SkotiqIconButton(
      icon: icon,
      tooltip: label,
      color: active ? SkotiqColors.of(context).success : null,
      onPressed: enabled ? onPressed : null,
    );
  }
}
