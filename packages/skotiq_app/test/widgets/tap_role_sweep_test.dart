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
];

/// Files that still hold a tap target with no role, with how many. Each is a
/// product fix (wrap it in `Semantics(button: true, enabled: …)`); when one
/// is fixed, drop its entry so the file is held to the rule.
const _knownWithoutRole = <String, int>{
  'lib/widgets/add_target_to_sequence_flow.dart': 1,
  'lib/widgets/altitude_chart.dart': 1,
  'lib/widgets/filter_set_picker.dart': 1,
  'lib/widgets/hips/hips_attribution_badge.dart': 1,
  'lib/widgets/image_preview/frame_overlay_controls.dart': 1,
  'lib/widgets/notes_panel/sentiment_and_prompt.dart': 1,
  'lib/widgets/profile_editor_dialog/helper_widgets.dart': 1,
};

void main() {
  test('every tappable under lib/widgets declares a role', () {
    expect(
      Directory('lib/widgets').existsSync(),
      isTrue,
      reason: 'run from the skotiq_app package root',
    );

    final perFile = <String, int>{};
    for (final site in tapsWithoutRole([
      'lib/widgets',
    ], pointerOnly: _pointerOnly)) {
      final file = site.substring(0, site.lastIndexOf(':'));
      perFile[file] = (perFile[file] ?? 0) + 1;
    }

    expect(
      perFile,
      equals(_knownWithoutRole),
      reason: 'a new entry is a tap target that assistive tech announces as '
          'disabled; a missing or lower entry is a fix, so update '
          '_knownWithoutRole to match',
    );
  });
}
