// Live (u1-audit, and again on 9.0.0 here): "polar" + Enter opened Plan >
// Framing on Polaris, not the Polar alignment screen.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/shell/command_palette/command_entry.dart';

CommandEntry _entry(
  String id,
  CommandGroup group,
  String label, {
  List<String> keywords = const [],
  bool movesMount = false,
}) =>
    CommandEntry(
      id: id,
      group: group,
      icon: const IconData(0),
      label: label,
      keywords: keywords,
      movesMount: movesMount,
      invoke: (_, __) {},
    );

void main() {
  final entries = [
    _entry('target', CommandGroup.targets, 'Polaris'),
    _entry('cluster', CommandGroup.targets, 'Polarissima Borealis (NGC3172)'),
    _entry('screen', CommandGroup.screens, 'Polar alignment'),
    _entry('setting', CommandGroup.settings, 'Polar alignment stale after'),
  ];

  test('Enter runs the best match, not the first group', () {
    expect(entries[bestCommandIndex(entries, 'polar')].id, 'screen');
  });

  test('among equal matches the first in display order wins', () {
    expect(entries[bestCommandIndex(entries, 'polar alignment')].id, 'screen');
    expect(entries[bestCommandIndex(entries, 'polaris')].id, 'target');
  });

  test('a screen named by the start of the query beats targets and settings',
      () {
    final ranked = [
      _entry('pleiades', CommandGroup.targets, 'Pleiades'),
      _entry('plan-setting', CommandGroup.settings, 'Plan'),
      _entry('plan', CommandGroup.screens, 'Plan'),
    ];
    expect(ranked[bestCommandIndex(ranked, 'pl')].id, 'plan');
    expect(ranked[bestCommandIndex(ranked, 'plan')].id, 'plan');
    // A screen that only contains the query does not jump the queue.
    final inner = [
      _entry('m31', CommandGroup.targets, 'M31'),
      _entry('imaging', CommandGroup.screens, 'Imaging'),
    ];
    expect(inner[bestCommandIndex(inner, 'm31')].id, 'm31');
  });

  test('a tool tagged by what was typed beats a setting named by it', () {
    final entries = [
      _entry('flat-wizard', CommandGroup.screens, 'Flat wizard',
          keywords: ['flats', 'take flats', 'flat frames']),
      _entry('framing', CommandGroup.screens, 'Framing',
          keywords: ['frame', 'fov']),
      _entry('tonight-focus', CommandGroup.screens, 'Tonight › Focus',
          keywords: ['focuser', 'jog']),
      _entry('flats-setting', CommandGroup.settings, 'Include flats at end'),
      _entry('focus-model', CommandGroup.settings, 'Focus model'),
      _entry('frame-maps', CommandGroup.settings, 'Frame quality maps'),
    ];
    expect(entries[bestCommandIndex(entries, 'flats')].id, 'flat-wizard');
    expect(entries[bestCommandIndex(entries, 'frame')].id, 'framing');
    expect(entries[bestCommandIndex(entries, 'focus')].id, 'tonight-focus');
    // A label still beats a keyword: "flat" names the Flat wizard itself.
    expect(entries[bestCommandIndex(entries, 'flat')].id, 'flat-wizard');
  });

  test('Enter never picks a row that moves the mount', () {
    final entries = [
      _entry('mount-tab', CommandGroup.screens, 'Tonight › Mount',
          keywords: ['park', 'unpark']),
      _entry('park', CommandGroup.actions, 'Park', movesMount: true),
      _entry('snapshot', CommandGroup.actions, 'Snapshot'),
      _entry('backup', CommandGroup.screens, 'Backup & restore',
          keywords: ['snapshot']),
    ];
    expect(entries[bestCommandIndex(entries, 'park')].id, 'mount-tab');
    // An action that moves nothing, named by the query, still runs.
    expect(entries[bestCommandIndex(entries, 'snapshot')].id, 'snapshot');
    // Alone, a mount move is still what Enter reaches.
    final only = [entries[1]];
    expect(only[bestCommandIndex(only, 'park')].id, 'park');
  });
}
