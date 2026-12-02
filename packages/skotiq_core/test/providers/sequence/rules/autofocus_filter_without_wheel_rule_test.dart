// A designated autofocus filter with no wheel connected: the run refuses to
// start, so pre-flight says so on each Autofocus step first.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';

class _FakeAppSettings extends AppSettingsNotifier {
  _FakeAppSettings(this.filter);

  final String filter;

  @override
  Future<AppSettingsState> build() async =>
      AppSettingsState(afAutofocusFilterName: filter);
}

Future<List<ValidationIssue>> _issues({required String filter}) async {
  final container = ProviderContainer(
    overrides: [
      appSettingsProvider.overrideWith(() => _FakeAppSettings(filter)),
    ],
  );
  addTearDown(container.dispose);
  await container.read(appSettingsProvider.future);
  final focus = AutofocusNode(name: 'Focus');
  final root = InstructionSetNode(name: 'Root', childIds: [focus.id]);
  final sequence = Sequence.create(
    name: 'T',
    nodes: {
      root.id: root,
      focus.id: focus.copyWith(parentId: root.id),
    },
    rootNodeId: root.id,
  );
  final validators = defaultRefAwareSequenceValidators;
  return container.read(
    Provider(
      (ref) => [
        for (final rule in validators)
          ...rule.validate(sequence, ValidationContext(ref)),
      ].where((i) => i.affectedNodeId == focus.id).toList(),
    ),
  );
}

void main() {
  test('an autofocus filter with no wheel is a pre-flight error', () async {
    final issues = await _issues(filter: 'L');
    final issue = issues.singleWhere(
      (i) => i.title == 'Autofocus filter needs a filter wheel',
    );
    expect(issue.severity, ValidationSeverity.error);
    expect(issue.description, contains('the L filter'));
  });

  test('no autofocus filter, no wheel needed', () async {
    final issues = await _issues(filter: '  ');
    expect(
      issues.where((i) => i.title == 'Autofocus filter needs a filter wheel'),
      isEmpty,
    );
  });
}
