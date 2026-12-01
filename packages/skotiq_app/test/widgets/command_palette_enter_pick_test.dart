// What Enter runs for the searches people type, against the real catalog:
// the tool a search names, and never a row that moves the mount.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/shell/command_palette/command_palette.dart';

import '../harness/harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Enter runs the tool a search names', (tester) async {
    await pumpAppScreen(tester, const CommandPalette(),
        size: const Size(1920, 1080));

    // The row Enter runs is the one marked selected; its label is its name,
    // then its hint.
    Future<String?> pick(String query) async {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump();
      final selected = find.descendant(
        of: find.byType(CommandPalette),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.selected == true,
        ),
      );
      if (selected.evaluate().isEmpty) return null;
      final label =
          (selected.evaluate().first.widget as Semantics).properties.label!;
      return label.split(', ').first;
    }

    const expected = <String, String>{
      // The audit's searches.
      'polar': 'Polar alignment',
      'flats': 'Flat wizard',
      'frame': 'Framing',
      'autofocus': 'Autofocus',
      'meridian': 'Meridian flip settings',
      'dark library': 'Darkroom › Calibration',
      'focus': 'Tonight › Focus',
      'fo': 'Tonight › Focus',
      // Mount moves open the Mount tab; Enter alone never moves the mount.
      'unpark': 'Tonight › Mount',
      'park': 'Tonight › Mount',
      'home': 'Tonight › Mount',
      'track': 'Tonight › Mount',
      'tracking': 'Tonight › Mount',
      'flip': 'Meridian flip settings',
      'center': 'Tonight › Solve',
      'dither': 'Tonight › Guide',
      // Actions that move nothing run by their name.
      'snapshot': 'Snapshot',
      'loop': 'Loop',
      'cooler': 'Cooler',
      'live stack': 'Start live stack',
      // Short prefixes still name a screen or a setting, not a tagged tab.
      'pl': 'Plan',
      'gu': 'Guiding',
      'se': 'Sequencer',
      'tr': 'Transparency weight',
    };
    final picks = <String, String?>{
      for (final query in expected.keys) query: await pick(query),
    };
    expect(picks, expected);
  });
}
