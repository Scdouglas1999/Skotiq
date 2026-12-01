// The rig card's TC mark says what moves the focuser: the Focuser setting's
// steps per degree. The line the autofocus history traces is shown beside it
// and is never presented as the compensation.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/shell/widgets/rig_card.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';

import '../../harness/pump_app_screen.dart';

class _Settings extends AppSettingsNotifier {
  _Settings(this._initial);
  final AppSettingsState _initial;

  @override
  Future<AppSettingsState> build() async => _initial;
}

class _Focuser extends FocuserStateNotifier {
  _Focuser(super.ref) {
    setConnecting('focuser-1');
    setConnected(hasTemperature: true);
    updatePosition(25000);
    updateTemperature(4.0);
  }
}

class _Wheel extends FilterWheelStateNotifier {
  _Wheel(super.ref) {
    setConnecting('wheel-1');
    setConnected(filterNames: const ['L']);
    updatePosition(0);
  }
}

class _History implements FocusHistory {
  @override
  Future<ProfileFocusData?> profileData(String profileId) async =>
      ProfileFocusData(
        profileId: profileId,
        dataPoints: [
          for (final (t, p) in const [(2.0, 10100), (4.0, 10200), (6.0, 10300)])
            FocusHistoryPoint(
              timestamp: DateTime.utc(2026, 11, 1),
              temperatureCelsius: t,
              focusPosition: p,
              hfr: 2.0,
              filterName: 'L',
            ),
        ],
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoAutofocusHistory implements PredictiveAfSettingsController {
  @override
  Future<PredictiveAfSettingsSnapshot> load({int? equipmentProfileId}) async =>
      const PredictiveAfSettingsSnapshot(
        config: PredictiveAfConfig(),
        models: [],
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<String> _tcLabel(WidgetTester tester, AppSettingsState settings) async {
  await pumpAppScreen(
    tester,
    const SizedBox(
      width: 220,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [RigCard(isExpanded: true)],
      ),
    ),
    size: const Size(1400, 900),
    settle: false,
    extraOverrides: [
      appSettingsProvider.overrideWith(() => _Settings(settings)),
      activeEquipmentProfileProvider.overrideWithValue(
        const EquipmentProfileModel(id: 7, name: 'Rig'),
      ),
      focuserStateProvider.overrideWith(_Focuser.new),
      filterWheelStateProvider.overrideWith(_Wheel.new),
      focusHistoryProvider.overrideWithValue(_History()),
      predictiveAfSettingsControllerProvider.overrideWithValue(
        _NoAutofocusHistory(),
      ),
    ],
  );
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  final tooltip = tester.widget<Tooltip>(
    find.ancestor(of: find.text('TC'), matching: find.byType(Tooltip)),
  );
  final label = tooltip.message!;
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  return label;
}

void main() {
  testWidgets(
    'the TC mark names the steps per degree that move the focuser and shows '
    'the autofocus history beside them',
    (tester) async {
      final label = await _tcLabel(
        tester,
        const AppSettingsState(tempCompensation: true, tempCoefficient: -12.0),
      );

      expect(label, contains('-12.0 steps/°C (Focuser setting)'));
      expect(label, contains('Autofocus history: 50.0 steps/°C'));
      expect(label, isNot(contains('predicted')));
    },
  );

  testWidgets('at 0 steps per degree the mark says the focuser is not moved', (
    tester,
  ) async {
    final label = await _tcLabel(
      tester,
      const AppSettingsState(tempCompensation: true, tempCoefficient: 0),
    );

    expect(label, contains('the focuser is not moved'));
  });

  testWidgets('compensation off says so', (tester) async {
    final label = await _tcLabel(
      tester,
      const AppSettingsState(tempCompensation: false),
    );

    expect(label, 'Temp compensation disabled');
  });
}
