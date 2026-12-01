// The stretch method is a plain select: one field face, as tall as the
// capture bar's other fields, with no second frame drawn around it.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/stretch_controls.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

class _FixedAutoStretchNotifier extends AutoStretchSettingsNotifier {
  _FixedAutoStretchNotifier(super.ref) {
    state = AutoStretchSettings.defaults();
  }

  @override
  Future<void> update(AutoStretchSettings newSettings) async {
    state = newSettings;
  }
}

void main() {
  testWidgets('the compact stretch method select carries no extra frame',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsDaoProvider.overrideWith(
            (ref) => throw StateError('unused by the test notifier'),
          ),
          autoStretchSettingsProvider
              .overrideWith((ref) => _FixedAutoStretchNotifier(ref)),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: Center(child: StretchControls(compact: true)),
          ),
        ),
      ),
    );

    final select = find.byType(SkotiqDropdown);
    expect(select, findsOneWidget);
    final slot =
        find.ancestor(of: select, matching: find.byType(SkotiqTooltip)).first;
    expect(
      tester.getSize(slot),
      tester.getSize(select),
      reason: 'the select draws its own field; a padded, bordered box around '
          'it is a second frame',
    );
  });
}
