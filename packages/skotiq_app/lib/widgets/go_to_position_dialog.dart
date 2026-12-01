import 'package:flutter/material.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// Modal for sending a focuser to a position or a rotator to an angle.
///
/// [T] is `int` for a whole-number position and `double` for an angle. The
/// move is awaited, and cancellation is truthful:
///  * before the move is submitted, Cancel backs out and never touches the
///    device;
///  * once a move is in flight the only way out is to stop the hardware: the
///    action row swaps Cancel for a Stop button that awaits [onHalt], and
///    back/Escape/barrier dismissal is routed to the same halt. A device that
///    cannot halt ([onHalt] null) keeps the dialog until the move ends;
///  * a failure of either the move or the halt keeps the dialog open with an
///    inline, retryable error, and the route is dismissed only after the move
///    succeeds or the halt completes.
class GoToPositionDialog<T extends num> extends StatefulWidget {
  /// Value the field starts on, usually where the device is now.
  final T? initialPosition;

  /// Lowest value the device takes.
  final num minPosition;

  /// Upper limit, or null when the driver has not reported one. A
  /// non-positive value from a broken or unknown driver is treated the same
  /// as null: the dialog then validates only the lower bound.
  final T? maxPosition;

  /// Performs the move. Resolves on success; throwing keeps the dialog open.
  final Future<void> Function(T position) onSubmit;

  /// Halts the device, awaited when the user aborts an in-flight move; null
  /// when the device cannot halt.
  final Future<void> Function()? onHalt;

  final String title;
  final String fieldLabel;
  final String submitLabel;
  final String busyLabel;

  /// Shown after the field's bounds, as in "0 - 360 degrees".
  final String? unit;

  /// A line over the field, such as why the range is a fallback.
  final String? notice;

  const GoToPositionDialog({
    super.key,
    this.initialPosition,
    required this.maxPosition,
    required this.onSubmit,
    required this.onHalt,
    this.minPosition = 0,
    this.title = 'Go to position',
    this.fieldLabel = 'Position',
    this.submitLabel = 'Go',
    this.busyLabel = 'Moving...',
    this.unit,
    this.notice,
  });

  @override
  State<GoToPositionDialog<T>> createState() => _GoToPositionDialogState<T>();
}

class _GoToPositionDialogState<T extends num>
    extends State<GoToPositionDialog<T>> {
  late final TextEditingController _controller;
  bool _submitting = false;
  bool _halting = false;
  bool _dismissed = false;
  String? _errorText;
  String? _haltError;

  bool get _whole => T == int;

  /// True while either the move or the halt is still resolving. Both the pop
  /// guard and the control layout key off this so nothing dismisses or
  /// re-submits mid-command.
  bool get _inFlight => _submitting || _halting;

  num get _min => widget.minPosition;

  /// A real, positive ceiling the driver reported, or null.
  num? get _knownMax {
    final max = widget.maxPosition;
    return (max != null && max > 0) ? max : null;
  }

  String _format(num value) => _whole || value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);

  @override
  void initState() {
    super.initState();
    final initial = widget.initialPosition;
    _controller = TextEditingController(
      text: initial == null
          ? ''
          : _whole
              ? initial.toString()
              : initial.toStringAsFixed(1),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _rangeHint {
    final unit = widget.unit == null ? '' : ' ${widget.unit}';
    final max = _knownMax;
    return max != null
        ? '${_format(_min)} - ${_format(max)}$unit'
        : '${_format(_min)} or greater$unit';
  }

  String get _rangeLine {
    final label = widget.fieldLabel.toLowerCase();
    final max = _knownMax;
    return max != null
        ? 'Enter target $label ($_rangeHint):'
        : 'Enter a target $label of ${_format(_min)} or greater. The driver '
            'did not report a maximum.';
  }

  /// Pops the route at most once. The move and halt futures can resolve in
  /// either order (or after the widget is gone).
  void _dismiss() {
    if (_dismissed || !mounted) return;
    _dismissed = true;
    Navigator.of(context).pop();
  }

  T? _parse(String text) {
    if (_whole) return int.tryParse(text) as T?;
    final value = double.tryParse(text);
    return value == null || !value.isFinite ? null : value as T;
  }

  Future<void> _submit() async {
    if (_inFlight) return;

    final position = _parse(_controller.text.trim());
    if (position == null) {
      setState(() =>
          _errorText = _whole ? 'Enter a whole number.' : 'Enter a number.');
      return;
    }
    final max = _knownMax;
    if (position < _min) {
      setState(() => _errorText =
          '${widget.fieldLabel} must be ${_format(_min)} or greater.');
      return;
    }
    if (max != null && position > max) {
      setState(() => _errorText = '${widget.fieldLabel} must be between '
          '${_format(_min)} and ${_format(max)}.');
      return;
    }

    setState(() {
      _submitting = true;
      _errorText = null;
    });

    try {
      await widget.onSubmit(position);
      if (!mounted) return;
      // A stop asked for mid-move owns dismissal, so the two futures never
      // both pop.
      if (_halting) {
        setState(() => _submitting = false);
        return;
      }
      _dismiss();
    } catch (e) {
      if (!mounted) return;
      // A halt in flight owns the visible error.
      setState(() {
        _submitting = false;
        if (!_halting) _errorText = 'Move failed: ${userFacingError(e)}';
      });
    }
  }

  /// Awaits a real hardware halt, then dismisses.
  Future<void> _halt() async {
    final onHalt = widget.onHalt;
    if (_halting || onHalt == null) return;
    setState(() {
      _halting = true;
      _haltError = null;
    });

    try {
      await onHalt();
      if (!mounted) return;
      _dismiss();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _halting = false;
        _haltError = 'Stop failed: ${userFacingError(e)}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final notice = widget.notice;
    return PopScope(
      canPop: !_inFlight,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_submitting && !_halting) _halt();
      },
      child: AlertDialog(
        title: Text(widget.title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (notice != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(notice, style: SkotiqTypography.caption),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_rangeLine, style: SkotiqTypography.bodySm),
            ),
            SkotiqTextField(
              label: widget.fieldLabel,
              hint: _rangeHint,
              controller: _controller,
              keyboardType: _whole
                  ? TextInputType.number
                  : const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
              enabled: !_inFlight,
              errorText: _errorText,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
            ),
            if (_haltError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _haltError!,
                  style: SkotiqTypography.caption
                      .copyWith(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
        actions: [
          if (!_inFlight)
            SkotiqButton(
              onPressed: () => Navigator.of(context).pop(),
              label: 'Cancel',
              variant: ButtonVariant.ghost,
              size: ButtonSize.small,
            )
          else if (widget.onHalt != null)
            SkotiqButton(
              onPressed: _halting ? null : _halt,
              isLoading: _halting,
              label: _halting ? 'Stopping...' : 'Stop',
              variant: ButtonVariant.destructive,
              size: ButtonSize.small,
            ),
          SkotiqButton(
            onPressed: _inFlight ? null : _submit,
            isLoading: _submitting,
            label: _submitting ? widget.busyLabel : widget.submitLabel,
            variant: ButtonVariant.primary,
            size: ButtonSize.small,
          ),
        ],
      ),
    );
  }
}
