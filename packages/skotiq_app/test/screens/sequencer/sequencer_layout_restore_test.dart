import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/router/sequencer_route.dart' show SequencerTab;
import 'package:skotiq_app/screens/sequencer/sequencer_screen.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

class _StoredSettings extends AppSettingsNotifier {
  _StoredSettings(this._initial);

  final AppSettingsState _initial;

  @override
  Future<AppSettingsState> build() async => _initial;
}

class _Unreadable extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() =>
      Future.error(StateError('settings unavailable'));
}

late SkotiqDatabase _database;

Future<ProviderContainer> _loaded(AppSettingsNotifier notifier) async {
  _database = SkotiqDatabase.forTesting(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(_database),
      appSettingsProvider.overrideWith(() => notifier),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await _database.close();
  });
  await container.read(appSettingsProvider.future).catchError(
        (Object _) => const AppSettingsState(),
      );
  return container;
}

Future<Map<String, String>> _rows() => _database.settingsDao.readRows([
      AppSettingDefs.sequencerToolboxCollapsed,
      AppSettingDefs.sequencerLeftPanelWidth,
      AppSettingDefs.sequencerToolboxTab,
    ]);

Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test('the sequencer opens with the layout stored last time', () async {
    final container = await _loaded(_StoredSettings(const AppSettingsState(
      sequencerToolboxCollapsed: true,
      sequencerPropertiesCollapsed: true,
      sequencerToolboxTab: 'targets',
      sequencerActiveTab: 2,
      sequencerLeftPanelWidth: 420,
      sequencerRightPanelWidth: 360,
    )));

    expect(container.read(sequencerToolboxCollapsedProvider), isTrue);
    expect(container.read(sequencerPropertiesCollapsedProvider), isTrue);
    expect(
      container.read(sequencerToolboxTabProvider),
      SequencerToolboxTab.targets,
    );
    expect(container.read(sequencerTabProvider), 2);
    expect(container.read(sequencerLeftPanelWidthProvider), 420);
    expect(container.read(sequencerRightPanelWidthProvider), 360);
  });

  test('a layout change is stored, the latest of a burst last', () async {
    final container = await _loaded(_StoredSettings(const AppSettingsState()));

    expect(container.read(sequencerTabProvider), SequencerTab.builder.index);
    container.read(sequencerToolboxCollapsedProvider.notifier).state = true;
    for (final width in [300.0, 320.0, 340.0]) {
      container.read(sequencerLeftPanelWidthProvider.notifier).state = width;
    }
    container.read(sequencerToolboxTabProvider.notifier).state =
        SequencerToolboxTab.snippets;
    await _settle();

    expect(await _rows(), {
      'sequencer.toolbox_collapsed': 'true',
      'sequencer.left_panel_width': '340.0',
      'sequencer.toolbox_tab': 'snippets',
    });
  });

  test('with settings unreadable the layout still holds for the session',
      () async {
    final container = await _loaded(_Unreadable());

    expect(container.read(sequencerToolboxCollapsedProvider), isFalse);
    container.read(sequencerToolboxCollapsedProvider.notifier).state = true;
    expect(container.read(sequencerToolboxCollapsedProvider), isTrue);
  });
}
