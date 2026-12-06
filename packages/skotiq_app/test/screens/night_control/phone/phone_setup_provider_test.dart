// "Set up your rig" is read off the "Before you start" rows: each step is
// done when its row is settled, and every row the steps do not stand for is
// left to "Before you start", so each check shows in exactly one place.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/night_control/data/session/before_you_start_provider.dart';
import 'package:skotiq_app/screens/night_control/night_control_contracts.dart';
import 'package:skotiq_app/screens/night_control/phone/phone_tonight_data.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

const _profile = EquipmentProfileModel(id: 1, name: 'Rig');

ChecklistItemVm _row(
  ChecklistItemId id,
  ChecklistItemState state, {
  Destination? destination,
}) =>
    ChecklistItemVm(
      id: id,
      state: state,
      title: NightText(id.name),
      destination: destination,
    );

const _folder = SettingsDestination(SettingsTopic.filesStorage);

PhoneSetupVm _read(
  List<ChecklistItemVm> rows, {
  EquipmentProfileModel? profile,
}) {
  final container = ProviderContainer(
    overrides: <Override>[
      nightBeforeYouStartProvider.overrideWithValue(rows),
      activeEquipmentProfileProvider.overrideWithValue(profile),
    ],
  );
  addTearDown(container.dispose);
  return container.read(phoneSetupProvider);
}

void main() {
  test('a fresh rig gets all six steps, the site first', () {
    final setup = _read(<ChecklistItemVm>[
      _row(ChecklistItemId.camera, ChecklistItemState.blocked),
      _row(ChecklistItemId.mount, ChecklistItemState.attention),
      _row(ChecklistItemId.solver, ChecklistItemState.attention),
      _row(ChecklistItemId.disk, ChecklistItemState.blocked,
          destination: _folder),
      _row(ChecklistItemId.weather, ChecklistItemState.attention),
      _row(ChecklistItemId.dawn, ChecklistItemState.attention),
      _row(ChecklistItemId.site, ChecklistItemState.attention),
      _row(ChecklistItemId.alerts, ChecklistItemState.attention),
    ]);
    expect(setup.showsCard, isTrue);
    expect(setup.steps.map((s) => s.id), PhoneSetupStepId.values);
    expect(setup.done, 0);
    expect(setup.next, PhoneSetupStepId.site);
    // The mount waits for the equipment step and the dawn rule for the
    // site, so nothing is left over.
    expect(setup.rest, isEmpty);
  });

  test('a step is done once its row settles', () {
    final setup = _read(
      <ChecklistItemVm>[
        _row(ChecklistItemId.camera, ChecklistItemState.ok),
        _row(ChecklistItemId.mount, ChecklistItemState.attention),
        _row(ChecklistItemId.solver, ChecklistItemState.ok),
        _row(ChecklistItemId.disk, ChecklistItemState.blocked,
            destination: _folder),
        _row(ChecklistItemId.weather, ChecklistItemState.attention),
      ],
      profile: _profile,
    );
    expect(setup.showsCard, isTrue);
    final done = {for (final s in setup.steps) s.id: s.done};
    expect(done[PhoneSetupStepId.site], isTrue);
    expect(done[PhoneSetupStepId.folder], isFalse);
    expect(done[PhoneSetupStepId.equipment], isTrue);
    expect(done[PhoneSetupStepId.solver], isTrue);
    expect(done[PhoneSetupStepId.weather], isFalse);
    expect(done[PhoneSetupStepId.alerts], isTrue);
    expect(setup.next, PhoneSetupStepId.folder);
    // With a profile the mount's own row is a check of its own.
    expect(
      setup.rest.map((r) => r.id),
      containsAll(<ChecklistItemId>[
        ChecklistItemId.camera,
        ChecklistItemId.mount,
        ChecklistItemId.solver,
      ]),
    );
  });

  test('with site, folder and profile set the card gives way', () {
    final rows = <ChecklistItemVm>[
      _row(ChecklistItemId.camera, ChecklistItemState.blocked),
      _row(ChecklistItemId.solver, ChecklistItemState.attention),
      _row(ChecklistItemId.disk, ChecklistItemState.ok),
    ];
    final setup = _read(rows, profile: _profile);
    expect(setup.showsCard, isFalse);
    expect(setup.rest, rows);
  });
}
