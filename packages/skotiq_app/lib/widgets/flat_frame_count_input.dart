import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/models.dart' show FlatWizardLimits;
import 'package:skotiq_ui/skotiq_ui.dart';

/// A typed count with steppers, the flat frame count's range unless given; a
/// typed value outside the range snaps back in the field.
class FlatFrameCountInput extends StatefulWidget {
  final int value;
  final ValueChanged<int> onChanged;

  const FlatFrameCountInput({
    super.key,
    required this.value,
    required this.onChanged,
    this.minValue = FlatWizardLimits.minFrameCount,
    this.maxValue = FlatWizardLimits.maxFrameCount,
    this.fewerTooltip = 'One fewer frame',
    this.moreTooltip = 'One more frame',
    this.enabled = true,
  });

  final int minValue;
  final int maxValue;
  final String fewerTooltip;
  final String moreTooltip;
  final bool enabled;

  @override
  State<FlatFrameCountInput> createState() => _FlatFrameCountInputState();
}

class _FlatFrameCountInputState extends State<FlatFrameCountInput> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.value}');
    _focusNode = FocusNode()..addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant FlatFrameCountInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Never overwrite what the user is mid-way through typing; the steppers and
    // the persisted settings still push their value in when the field is idle.
    if (_focusNode.hasFocus) return;
    if (widget.value != oldWidget.value ||
        int.tryParse(_controller.text) != widget.value) {
      _controller.text = '${widget.value}';
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (!_focusNode.hasFocus) _commit();
  }

  /// Apply the typed text, then normalize the field to whatever survived
  /// clamping — a blank or out-of-range entry snaps back visibly instead of
  /// leaving the field disagreeing with the run it will start.
  void _commit() {
    final typed = int.tryParse(_controller.text.trim());
    final resolved = typed == null
        ? widget.value
        : typed.clamp(widget.minValue, widget.maxValue);
    if (resolved != widget.value) widget.onChanged(resolved);
    if (_controller.text != '$resolved') _controller.text = '$resolved';
  }

  void _step(int delta) {
    final next = (widget.value + delta).clamp(widget.minValue, widget.maxValue);
    if (next == widget.value) return;
    _controller.text = '$next';
    widget.onChanged(next);
  }

  /// Width of the typed count field: three digits plus the field's padding.
  static const double _fieldWidth = 62;

  @override
  Widget build(BuildContext context) {
    // A stepper around a typed field: the count runs to 999.
    //
    // The TapRegion drops focus on a tap anywhere else on every platform
    // (Flutter keeps focus on a touch outside so a phone keyboard stays up),
    // so the field commits before a press on Start reads the count.
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SkotiqIconButton(
          icon: LucideIcons.minus,
          tooltip: widget.fewerTooltip,
          size: IconButtonSize.sm,
          onPressed: widget.enabled && widget.value > widget.minValue
              ? () => _step(-1)
              : null,
        ),
        const SizedBox(width: SkotiqTokens.spaceXs),
        // Flexible: a form row's control column narrows to 72 px on a phone.
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _fieldWidth),
            child: TapRegion(
              onTapOutside: (_) {
                if (_focusNode.hasFocus) _focusNode.unfocus();
              },
              child: SkotiqTextField(
                controller: _controller,
                focusNode: _focusNode,
                enabled: widget.enabled,
                textAlign: TextAlign.center,
                keyboardType: TextInputType.number,
                dense: true,
                mono: true,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(3),
                ],
                onSubmitted: (_) => _commit(),
              ),
            ),
          ),
        ),
        const SizedBox(width: SkotiqTokens.spaceXs),
        SkotiqIconButton(
          icon: LucideIcons.plus,
          tooltip: widget.moreTooltip,
          size: IconButtonSize.sm,
          onPressed: widget.enabled && widget.value < widget.maxValue
              ? () => _step(1)
              : null,
        ),
      ],
    );
  }
}
