// The palette shows its items in sentence case and colors each group by its
// PaletteGroup. Built-in items are authored that way; a plugin's node names
// are shown lowered while the node keeps the plugin's name.

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer palette({List<PluginNodeBlueprint> plugins = const []}) {
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(
          SkotiqDatabase.forTesting(NativeDatabase.memory()),
        ),
        pluginNodeBlueprintsProvider.overrideWithValue(plugins),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('built-in items are authored in sentence case', () {
    final categories = palette().read(nodePaletteProvider);
    expect(categories, isNotEmpty);
    for (final category in categories) {
      for (final item in category.items) {
        expect(item.label, item.name);
        expect(paletteSentenceCase(item.name), item.name);
      }
    }
  });

  test('every built-in group has its own PaletteGroup', () {
    final groups = [
      for (final category in palette().read(nodePaletteProvider))
        category.group,
    ];
    expect(groups.toSet().length, groups.length);
    expect(groups, isNot(contains(PaletteGroup.plugins)));
  });

  test('a plugin node is shown in sentence case and keeps its name', () {
    final categories = palette(
      plugins: const [
        PluginNodeBlueprint(
          pluginId: 'com.example',
          nodeTypeId: 'darks',
          pluginName: 'Example',
          name: 'Take Dark Frames With AF',
          description: '',
          category: 'Calibration',
        ),
      ],
    ).read(nodePaletteProvider);
    final plugin = categories.singleWhere(
      (c) => c.group == PaletteGroup.plugins,
    );
    final item = plugin.items.single;
    expect(item.label, 'Take dark frames with AF');
    expect(item.createNode().name, 'Take Dark Frames With AF');
  });
}
