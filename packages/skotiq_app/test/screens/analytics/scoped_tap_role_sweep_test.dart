// No screen in the analytics family may ship a tap target that publishes no
// role.
//
// Pinning individual chips leaves the class alive, so this sweeps the whole
// surface. It is a source scan rather than a widget drive because most of these
// sites need a live database, a run, or a solved frame to render at all — the
// structural rule holds without any of that.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../support/tap_role_scan.dart';

/// The directories this batch owns.
const _scoped = <String>[
  'lib/screens/analytics',
  'lib/screens/science',
  'lib/screens/discover/mosaic',
  'lib/screens/discover/collaborative_sky',
  'lib/screens/suggestions',
  'lib/screens/transients',
  'lib/screens/diagnostics',
];

/// Sites that are drags, not taps: a lasso and a 3-D orbit have no button role
/// to declare and are operated by pointer only.
const _gestureOnly = <String>[
  'lib/screens/analytics/session_review/widgets/sub_cull_rail.dart',
  'lib/screens/analytics/widgets/science_surface_explorer.dart',
];

void main() {
  test('every tappable in this batch declares a role', () {
    expect(
      Directory('lib/screens').existsSync(),
      isTrue,
      reason: 'run from the skotiq_app package root',
    );

    final offenders = tapsWithoutRole(_scoped, pointerOnly: _gestureOnly);

    expect(
      offenders,
      isEmpty,
      reason: 'these tap targets publish an action with no role, so assistive '
          'tech announces each as a disabled panel:\n${offenders.join('\n')}',
    );
  });
}
