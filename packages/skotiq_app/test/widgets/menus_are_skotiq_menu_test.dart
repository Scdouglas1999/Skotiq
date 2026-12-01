// Every menu of choices in the app opens through SkotiqMenu (showSkotiqMenu,
// showSkotiqMenuAt, showSkotiqMenuAtRect, SkotiqMenuButton, SkotiqMenuChip),
// so they share one row height, one surface and one way of saying why a row
// is disabled. The two left are popovers of live controls, not menus.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _popovers = {
  // The transient alert feed: a list with its own "View all", opened from
  // the title bar above the shell's navigator.
  'lib/screens/shell/widgets/transient_alert_badge.dart',
  // The catalog overlay settings: switches and a select that stay open while
  // they are adjusted.
  'lib/screens/imaging/widgets/imaging_preview_toolbar.dart',
};

final _rawMenu = RegExp(r'\bPopupMenuButton\s*<|\bshowMenu\s*[<(]');

void main() {
  test('no raw Material menu outside the two popovers', () {
    final raw = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        if (_rawMenu.hasMatch(line)) raw.add('${file.path}:${i + 1}');
      }
    }
    final outside = raw
        .where((site) => !_popovers.any((path) => site.startsWith('$path:')))
        .toList();
    expect(outside, isEmpty);
    expect(
      {for (final site in raw) site.substring(0, site.lastIndexOf(':'))},
      _popovers,
      reason: 'each popover still opens its own route; drop it from the list '
          'when it moves',
    );
  });
}
