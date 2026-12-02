// No shared widget under lib/widgets may ship a tap target that publishes no
// role (see tapsWithoutRole).
//
// A source scan rather than a widget drive: most of these widgets need a
// device, a frame or a live database to render, and the structural rule holds
// without any of that.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../support/tap_role_scan.dart';

/// Taps that pick a point on a canvas: the position is the input, so there is
/// no button role to declare.
const _pointerOnly = <String>[
  // Picks the catalog object under the pointer and shows hover details.
  'lib/widgets/catalog_overlay_widget.dart',
  // Picks the guide star under the pointer.
  'lib/widgets/guide_star_view.dart',
  // Pans the frame with a drag; it has no tap.
  'lib/widgets/image_preview/preview_viewport.dart',
];

void main() {
  test('every tappable under lib/widgets declares a role', () {
    expect(
      Directory('lib/widgets').existsSync(),
      isTrue,
      reason: 'run from the skotiq_app package root',
    );

    expect(
      tapsWithoutRole(['lib/widgets'], pointerOnly: _pointerOnly),
      isEmpty,
      reason: 'a bare tap target is announced as disabled by assistive tech; '
          'wrap it in Semantics(button: true, enabled: …)',
    );
  });
}
