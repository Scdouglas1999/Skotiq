// Every run started from the app refocuses on the interval trigger from
// Settings, whether or not its plan has an Autofocus step. On 2026-12-16 an
// interval autofocus ran in a plan with none, and nothing before the run said
// it would. Pre-flight says so.
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/src/providers/sequence/rules/equipment_rules.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';

class _FakeFocuserNotifier extends StateNotifier<FocuserState>
    implements FocuserStateNotifier {
  _FakeFocuserNotifier(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAppSettings extends AppSettingsNotifier {
  _FakeAppSettings(this.minutes);
  final int minutes;

  @override
  Future<AppSettingsState> build() async =>
      AppSettingsState(autoFocusEveryMinutes: minutes);
}

Future<List<ValidationIssue>> _issues(
  List<SequenceNode> steps, {
  int minutes = 60,
  int? frames,
  bool focuser = true,
}) async {
  final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      focuserStateProvider.overrideWith(
        (ref) => _FakeFocuserNotifier(
          FocuserState(
            connectionState: focuser
                ? DeviceConnectionState.connected
                : DeviceConnectionState.disconnected,
          ),
        ),
      ),
      appSettingsProvider.overrideWith(() => _FakeAppSettings(minutes)),
    ],
  );
  addTearDown(container.dispose);
  await container.read(appSettingsProvider.future);
  if (frames != null) {
    await container
        .read(sequencerDefaultsProvider.notifier)
        .updateAutofocusDefaults(intervalFrames: frames);
  }
  final root = InstructionSetNode(
    name: 'Root',
    childIds: [for (final step in steps) step.id],
  );
  final sequence = Sequence.create(
    name: 'T',
    nodes: {
      root.id: root,
      for (final step in steps) step.id: step.copyWith(parentId: root.id),
    },
    rootNodeId: root.id,
  );
  return container.read(
    Provider(
      (ref) =>
          IntervalAutofocusRule().validate(sequence, ValidationContext(ref)),
    ),
  );
}

void main() {
  test('a plan of lights says the run refocuses on its own', () async {
    final issues = await _issues([ExposureNode(count: 30, durationSecs: 3)]);
    expect(issues, hasLength(1));
    expect(issues.single.severity, ValidationSeverity.info);
    expect(issues.single.code, 'interval_autofocus_active');
    expect(
      issues.single.description,
      'The run refocuses every 25 frames or 60 min, whichever comes first, in '
      'addition to any Autofocus step in the plan.',
    );
  });

  test('a cadence at 0 is left out, and both at 0 say nothing', () async {
    final frames = await _issues([ExposureNode(count: 30)], minutes: 0);
    expect(
      frames.single.description,
      'The run refocuses every 25 frames in addition to any Autofocus step in '
      'the plan.',
    );
    final minutes = await _issues([ExposureNode(count: 30)], frames: 0);
    expect(
      minutes.single.description,
      'The run refocuses every 60 min in addition to any Autofocus step in the '
      'plan.',
    );
    final off = await _issues([ExposureNode(count: 30)], minutes: 0, frames: 0);
    expect(off, isEmpty);
  });

  test('nothing without lights or without a focuser', () async {
    expect(
      await _issues([ExposureNode(count: 30, frameType: FrameType.dark)]),
      isEmpty,
    );
    expect(await _issues([ExposureNode(count: 30)], focuser: false), isEmpty);
  });
}
