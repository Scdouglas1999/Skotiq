import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:skotiq_design/skotiq_design.dart';

import '../utils/touch_target.dart';
import '../theme/skotiq_decorations.dart';
import '../theme/skotiq_icons.dart';
import '../utils/field_width.dart';
import 'skotiq_icon_button.dart';

/// Field heights in logical pixels (03 §3.3: `inputHeight` 32, dense 28).
const double fieldHeight = SkotiqTokens.inputHeight;
const double fieldHeightDense = SkotiqTokens.inputHeightSm;

/// Horizontal padding inside a field (`observatory.css` `.field`).
const double fieldHorizontalPadding = SkotiqTokens.inputPaddingHorizontal;

/// Leading icon size inside a field, in logical pixels (05 §8: 14 muted).
const double fieldIconSize = SkotiqTokens.iconXs;

/// A single-line text or number field on the Observatory scale.
///
/// 32px tall, 28 with [dense]. The [SkotiqDecorations.field] face is a
/// `well` fill with a near-invisible resting ring that becomes a real 1px
/// neutral line on focus and `error` on error — the one place in this
/// language where a border carries state.
///
/// The [label] parameter still renders a caption ABOVE the field for the call
/// sites that have not moved yet; new code puts the label to the LEFT with
/// `FormRow(label: …, child: SkotiqTextField(…))`.
class SkotiqTextField extends StatefulWidget {
  final String? initialValue;
  final String? hint;
  final String? label;
  final IconData? prefixIcon;
  final Widget? suffixWidget;
  final String? suffix;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// A tap outside the field; null keeps the platform's default (desktop
  /// drops focus).
  final TapRegionCallback? onTapOutside;
  final TextInputAction? textInputAction;
  final bool obscureText;
  final bool? autocorrect;
  final bool? enableSuggestions;
  final TextInputType? keyboardType;
  final int maxLines;

  /// A multi-line field starts this many lines tall and grows to [maxLines];
  /// null keeps it [maxLines] tall.
  final int? minLines;
  final String? errorText;

  /// Draws the error ring without an error line, for a field whose message
  /// is shown beside it.
  final bool invalid;
  final bool enabled;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final List<TextInputFormatter>? inputFormatters;
  final TextAlign textAlign;

  /// 28px instead of 32 — for a field inside a toolbar or a dense row.
  final bool dense;

  /// Renders the value in [SkotiqTypography.inputMono] with tabular
  /// figures. Every numeric field sets this, so a column of numbers lines up
  /// digit under digit instead of drifting with the glyph widths.
  final bool mono;

  /// Take focus as soon as the field is mounted. Needed by fields that are the
  /// sole purpose of a dialog, so the user can type immediately.
  final bool autofocus;

  const SkotiqTextField({
    super.key,
    this.initialValue,
    this.hint,
    this.label,
    this.prefixIcon,
    this.suffixWidget,
    this.suffix,
    this.onChanged,
    this.onSubmitted,
    this.onTapOutside,
    this.textInputAction,
    this.obscureText = false,
    this.autocorrect,
    this.enableSuggestions,
    this.keyboardType,
    this.maxLines = 1,
    this.minLines,
    this.errorText,
    this.invalid = false,
    this.enabled = true,
    this.controller,
    this.focusNode,
    this.inputFormatters,
    this.textAlign = TextAlign.start,
    this.dense = false,
    this.mono = false,
    this.autofocus = false,
  });

  /// The field's height in logical pixels. Null for a multi-line field, which
  /// grows with its content.
  double? get height =>
      maxLines == 1 ? (dense ? fieldHeightDense : fieldHeight) : null;

  @override
  State<SkotiqTextField> createState() => _SkotiqTextFieldState();
}

class _SkotiqTextFieldState extends State<SkotiqTextField> {
  late FocusNode _focusNode;
  late TextEditingController _controller;
  bool _isFocused = false;

  @override
  void initState() {
    super.initState();
    _focusNode = widget.focusNode ?? FocusNode();
    _controller =
        widget.controller ?? TextEditingController(text: widget.initialValue);
    _focusNode.addListener(_handleFocusChange);
  }

  /// A field given a new controller or focus node uses it from then on; one
  /// it made for itself is disposed when it is replaced.
  @override
  void didUpdateWidget(SkotiqTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      if (oldWidget.controller == null) _controller.dispose();
      _controller =
          widget.controller ??
          TextEditingController(text: oldWidget.controller?.text);
    }
    if (widget.focusNode != oldWidget.focusNode) {
      _focusNode.removeListener(_handleFocusChange);
      if (oldWidget.focusNode == null) _focusNode.dispose();
      _focusNode = widget.focusNode ?? FocusNode();
      _focusNode.addListener(_handleFocusChange);
      _isFocused = _focusNode.hasFocus;
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    if (widget.focusNode == null) _focusNode.dispose();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _handleFocusChange() {
    if (!mounted || _isFocused == _focusNode.hasFocus) return;
    setState(() => _isFocused = _focusNode.hasFocus);
  }

  TextStyle _valueStyle(SkotiqColors colors) {
    return (widget.mono ? SkotiqTypography.inputMono : SkotiqTypography.input)
        .copyWith(
          color: widget.enabled ? colors.textPrimary : colors.textMuted,
        );
  }

  InputDecoration _collapsedDecoration(
    TextStyle hintStyle,
    SkotiqColors colors,
  ) {
    // Collapsed: the chrome lives on the wrapping well, not on Material's
    // InputDecorator. An outline decorator with `isDense` sizes its *fill* to
    // the text line (~20px) and top-aligns that fill inside a 32px slot, which
    // is why capture-bar fields sat high against Snapshot/Loop and why a
    // FormRow's well did not share a center line with its label.
    //
    // Borders and padding are set explicitly so Theme.inputDecorationTheme
    // (outline + 8px vertical inset) cannot leak back in through applyDefaults.
    return InputDecoration(
      isCollapsed: true,
      isDense: true,
      // The platform's VisualDensity (-8px on desktop's compact default) is
      // folded into the decorator's baseline math as phantom vertical room;
      // `textAlignVertical.center` then drops the editable 4px below its own
      // slot, which is what sat the digits low in the well. Pin standard so
      // the input fills the slot identically on every platform.
      visualDensity: VisualDensity.standard,
      filled: false,
      hintText: widget.hint,
      hintStyle: hintStyle,
      counterText: '',
      contentPadding: EdgeInsets.zero,
      // There is no floating label; `always` is what keeps the unit suffix
      // visible on an empty, unfocused field. The decorator hides affixes
      // until the field holds text or focus.
      floatingLabelBehavior: FloatingLabelBehavior.always,
      // The decorator lays the unit out on the input's baseline, so it reads
      // as a suffix of the value rather than a caption floating at the row's
      // center line. height 1.0 keeps its line inside the 14px slot.
      suffix: widget.suffix == null
          ? null
          : ExcludeSemantics(
              child: Text(
                widget.suffix!,
                style: SkotiqTypography.caption.copyWith(
                  color: colors.textMuted,
                  height: 1.0,
                  leadingDistribution: TextLeadingDistribution.even,
                ),
              ),
            ),
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      disabledBorder: InputBorder.none,
      errorBorder: InputBorder.none,
      focusedErrorBorder: InputBorder.none,
    );
  }

  Widget _input({
    required TextStyle textStyle,
    required InputDecoration decoration,
    required int maxLines,
    int? minLines,
    StrutStyle? strutStyle,
    double? cursorHeight,
  }) {
    return TextFormField(
      controller: _controller,
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      onChanged: widget.onChanged,
      onFieldSubmitted: widget.onSubmitted,
      onTapOutside: widget.onTapOutside,
      textInputAction: widget.textInputAction,
      obscureText: widget.obscureText,
      autocorrect: widget.autocorrect ?? !widget.obscureText,
      enableSuggestions: widget.enableSuggestions ?? !widget.obscureText,
      keyboardType: widget.keyboardType,
      inputFormatters: widget.inputFormatters,
      textAlign: widget.textAlign,
      maxLines: maxLines,
      minLines: minLines,
      enabled: widget.enabled,
      textAlignVertical: TextAlignVertical.center,
      scrollPadding: EdgeInsets.zero,
      style: textStyle,
      strutStyle: strutStyle,
      cursorHeight: cursorHeight,
      decoration: decoration,
    );
  }

  Widget _singleLineWell(SkotiqColors colors, BoxDecoration well) {
    final textStyle = _valueStyle(colors);
    final fontSize = textStyle.fontSize ?? 14;
    // Tight em-box: the named `input` style carries height 1.43 (~20px) for
    // multi-line copy. Inside a 32px well that line box plus Material's caret
    // prototype sits the glyphs low against the suffix and the prefix icon.
    // Height 1.0 at the font size, forced as the strut, and a box that tall
    // lets the Row center the value with the 14px icon and the unit caption.
    final lineStyle = textStyle.copyWith(
      height: 1.0,
      leadingDistribution: TextLeadingDistribution.even,
    );
    final hintStyle = lineStyle.copyWith(color: colors.textMuted);
    // One line at the reader's text size: a slot of the bare font size cut
    // the value and the placeholder off at 1.3x text.
    final lineHeight = MediaQuery.textScalerOf(context).scale(fontSize);
    final wellHeight = widget.height;
    final input = SizedBox(
      height: lineHeight,
      child: _input(
        textStyle: lineStyle,
        decoration: _collapsedDecoration(hintStyle, colors),
        maxLines: 1,
        cursorHeight: lineHeight,
        strutStyle: StrutStyle(
          fontSize: fontSize,
          height: 1.0,
          leading: 0,
          forceStrutHeight: true,
          fontFamily: textStyle.fontFamily,
        ),
      ),
    );

    // [FieldWidthBox] hands down a tight width, the slot or the content's, so
    // the Row below stays `MainAxisSize.max` with a tight [Flexible] in both.
    return FieldWidthBox(
      // Listener, not GestureDetector: a tap recognizer would publish its own
      // tappable node and steal the label off the text field.
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: widget.enabled
            ? (_) {
                if (!_focusNode.hasFocus) _focusNode.requestFocus();
              }
            : null,
        child: _touchBox(
          Container(
            // The well grows only when the scaled line would not fit inside it.
            height: wellHeight == null
                ? null
                : math.max(wellHeight, lineHeight + 2 * SkotiqTokens.spaceXs),
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(
              horizontal: fieldHorizontalPadding,
            ),
            decoration: well,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                if (widget.prefixIcon != null) ...<Widget>[
                  ExcludeSemantics(
                    child: Icon(
                      widget.prefixIcon,
                      size: fieldIconSize,
                      color: _isFocused && widget.enabled
                          ? colors.textSecondary
                          : colors.textMuted,
                    ),
                  ),
                  const SizedBox(width: SkotiqTokens.spaceSm),
                ],
                Expanded(child: input),
                if (widget.suffixWidget != null) widget.suffixWidget!,
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// On a touch platform a standard single-line field sits centered in a
  /// [SkotiqTouchTarget.minExtent] box, the split [SkotiqDropdown] makes: the
  /// painted well keeps its height and the whole box focuses the field, so a
  /// form's rows space evenly whichever control each row holds. A dense field
  /// is for strips that are already one control tall and keeps its height.
  Widget _touchBox(Widget well) {
    final box = SkotiqTouchTarget.minExtent(context);
    final wellHeight = widget.height;
    if (widget.dense || wellHeight == null || box <= wellHeight) return well;
    return SizedBox(
      height: box,
      child: Center(child: well),
    );
  }

  Widget _multilineField(SkotiqColors colors, BoxDecoration well) {
    final textStyle = _valueStyle(colors);
    final ring = well.border!.top.color;
    OutlineInputBorder outline(Color color) => OutlineInputBorder(
      borderRadius: SkotiqTokens.borderRadiusSm,
      borderSide: BorderSide(color: color),
    );
    return _input(
      textStyle: textStyle,
      decoration: InputDecoration(
        isDense: true,
        // Same platform-density pin as the collapsed single-line well.
        visualDensity: VisualDensity.standard,
        hintText: widget.hint,
        hintStyle: textStyle.copyWith(color: colors.textMuted),
        filled: true,
        fillColor: well.color,
        counterText: '',
        contentPadding: const EdgeInsets.symmetric(
          horizontal: fieldHorizontalPadding,
          vertical: SkotiqTokens.spaceSm,
        ),
        border: outline(ring),
        enabledBorder: outline(ring),
        focusedBorder: outline(ring),
        disabledBorder: outline(ring),
        errorBorder: outline(colors.error),
        focusedErrorBorder: outline(colors.error),
        suffixIcon: widget.suffixWidget,
      ),
      maxLines: widget.maxLines,
      minLines: widget.minLines,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final hasError = widget.errorText != null && widget.errorText!.isNotEmpty;
    final well = SkotiqDecorations.field(
      colors,
      focused: _isFocused && widget.enabled,
      hasError: hasError || widget.invalid,
    );

    final field = widget.maxLines == 1
        ? _singleLineWell(colors, well)
        : _multilineField(colors, well);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (widget.label != null) ...<Widget>[
          Text(
            widget.label!,
            style: SkotiqTypography.caption.copyWith(
              color: _isFocused ? colors.textPrimary : colors.textSecondary,
            ),
          ),
          const SizedBox(height: SkotiqTokens.spaceXs),
        ],
        // The caption above is a sibling of the field, so the field itself
        // reached assistive tech as an anonymous text box — a settings leaf
        // full of them announced fifteen identical unnamed fields.
        Semantics(label: widget.label, child: field),
        if (hasError) ...<Widget>[
          const SizedBox(height: SkotiqTokens.spaceXs),
          Text(
            widget.errorText!,
            style: SkotiqTypography.captionSm.copyWith(color: colors.error),
          ),
        ],
      ],
    );
  }
}

/// The one search field: a 32px [SkotiqTextField] with a leading search glyph
/// and a clear button that appears once there is text.
///
/// Every list toolbar uses this, so a search box is the same height on every
/// screen. It fills the width it is given: a toolbar gives it 240 to 360.
class SkotiqSearchField extends StatefulWidget {
  const SkotiqSearchField({
    super.key,
    required this.hint,
    this.onChanged,
    this.onSubmitted,
    this.controller,
    this.focusNode,
    this.autofocus = false,
  });

  /// What can be searched, as a short phrase: "Search targets".
  final String hint;

  /// Called with the new query, and with an empty string when cleared.
  final ValueChanged<String>? onChanged;

  final ValueChanged<String>? onSubmitted;

  final TextEditingController? controller;

  final FocusNode? focusNode;

  final bool autofocus;

  /// The field's height in logical pixels.
  static const double height = fieldHeight;

  @override
  State<SkotiqSearchField> createState() => _SkotiqSearchFieldState();
}

class _SkotiqSearchFieldState extends State<SkotiqSearchField> {
  TextEditingController? _ownController;

  TextEditingController get _controller =>
      widget.controller ?? (_ownController ??= TextEditingController());

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onText);
  }

  @override
  void didUpdateWidget(SkotiqSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.controller ?? _ownController;
    if (previous != _controller) {
      previous?.removeListener(_onText);
      _controller.addListener(_onText);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onText);
    _ownController?.dispose();
    super.dispose();
  }

  /// Rebuilds only when the clear button has to appear or go.
  bool _hadText = false;

  void _onText() {
    final hasText = _controller.text.isNotEmpty;
    if (hasText == _hadText) return;
    setState(() => _hadText = hasText);
  }

  void _clear() {
    _controller.clear();
    widget.onChanged?.call('');
  }

  @override
  Widget build(BuildContext context) {
    _hadText = _controller.text.isNotEmpty;
    return SkotiqTextField(
      controller: _controller,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      hint: widget.hint,
      prefixIcon: SkotiqIcons.search,
      textInputAction: TextInputAction.search,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      suffixWidget: _hadText
          ? SkotiqIconButton(
              icon: SkotiqIcons.close,
              tooltip: 'Clear search',
              size: IconButtonSize.sm,
              onPressed: _clear,
            )
          : null,
    );
  }
}
