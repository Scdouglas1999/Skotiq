import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// Fails when [select] (one [SkotiqDropdown]) sits inside a bordered box of
/// its caller's: the select draws its own field, so such a box is a second
/// frame. Looks from the select up to the row, column or wrap that lays it
/// out, and expects the select to fill the slot it is given.
void expectSelectHasOneFrame(WidgetTester tester, Finder select) {
  expect(select, findsOneWidget);
  final selectSize = tester.getSize(select);
  var frames = 0;
  var slot = selectSize;
  tester.element(select).visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is MultiChildRenderObjectWidget) return false;
    if (widget is DecoratedBox) {
      final decoration = widget.decoration;
      if (decoration is BoxDecoration && decoration.border != null) frames++;
    }
    final box = ancestor.renderObject;
    if (box is RenderBox && box.hasSize) slot = box.size;
    return true;
  });
  expect(
    frames,
    0,
    reason: 'a bordered box around the select is a second frame',
  );
  expect(
    slot,
    selectSize,
    reason: 'the select is the whole control in its slot, with no padding '
        'around it',
  );
}
