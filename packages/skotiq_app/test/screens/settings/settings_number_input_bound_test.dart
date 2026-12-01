import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

import '../../harness/harness.dart';

class _RecordingSettings extends AppSettingsNotifier {
  final List<(String, Object?)> writes = [];

  @override
  Future<AppSettingsState> build() async => const AppSettingsState();

  @override
  Future<void> set<T>(Setting<T> setting, T value) async {
    writes.add((setting.key, value));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a bound row shows its value and writes within the table bounds',
      (tester) async {
    final settings = _RecordingSettings();
    await pumpAppScreen(
      tester,
      Column(
        children: [
          SettingsNumberInput.of(
            AppSettingDefs.ditherEveryFrames,
            settings: const AppSettingsState(ditherEveryFrames: 5),
          ),
          const TextField(key: ValueKey('other-field')),
        ],
      ),
      extraOverrides: [appSettingsProvider.overrideWith(() => settings)],
    );

    final input = find.byType(SettingsNumberInput);
    expect(
      find.descendant(of: input, matching: find.text('5')),
      findsOneWidget,
    );

    await tester.enterText(
      find.descendant(of: input, matching: find.byType(TextField)),
      '30',
    );
    await tester.tap(find.byKey(const ValueKey('other-field')));
    await tester.pump();

    expect(settings.writes, [('dither_every_frames', 20)]);
  });

  test('a row narrower than the table keeps its own bound', () {
    final row = SettingsNumberInput.of(
      AppSettingDefs.polarAlignmentMaxAgeDays,
      settings: const AppSettingsState(),
      max: 90,
    );
    expect((row.min, row.max), (0, 90));
    final table = SettingsNumberInput.of(
      AppSettingDefs.centeringToleranceArcsec,
      settings: const AppSettingsState(),
    );
    expect((table.min, table.max), (1, 600));
  });
}
