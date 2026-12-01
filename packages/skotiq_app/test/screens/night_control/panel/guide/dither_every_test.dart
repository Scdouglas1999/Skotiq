import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/night_control/data/plan/night_plan_inputs.dart';
import 'package:skotiq_app/screens/night_control/data/plan/plan_steps_provider.dart';
import 'package:skotiq_app/screens/night_control/panel/guide/guide_metrics.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

class _NoAppDither extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async =>
      const AppSettingsState(ditherEnabled: false);
}

class _AppDitherEvery3 extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async =>
      const AppSettingsState(ditherEnabled: true, ditherEveryFrames: 3);
}

NightPlanEntry _running(SequenceNode node) => NightPlanEntry(
      node: node,
      depth: 1,
      multiplier: 1,
      openEnded: false,
    );

Future<int?> _ditherEvery(
  NightPlanEntry active, {
  String? exposingFilter,
}) async {
  final container = ProviderContainer(
    overrides: [
      appSettingsProvider.overrideWith(_AppDitherEvery3.new),
      nightActiveStepProvider.overrideWithValue(active),
      runRecordProvider.overrideWith(
        (ref) => RunRecordNotifier(
          ref,
          RunRecord(progress: SequenceProgress(currentFilter: exposingFilter)),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(appSettingsProvider.future);
  return container.read(nightDitherEveryProvider);
}

void main() {
  test(
      'a smart exposure whose plans have no cadence does not dither, '
      'whatever the app says', () async {
    final every = await _ditherEvery(
      _running(
        SmartExposureNode(
          id: 'lr',
          plans: const [
            FilterPlan(filterName: 'L', count: 20),
            FilterPlan(filterName: 'R', count: 10),
          ],
        ),
      ),
    );
    expect(every, isNull);
  });

  test('a smart exposure dithers on the cadence of the filter it exposes',
      () async {
    final every = await _ditherEvery(
      _running(
        SmartExposureNode(
          id: 'lr',
          plans: const [
            FilterPlan(filterName: 'L', count: 20, ditherEvery: 2),
            FilterPlan(filterName: 'R', count: 10, ditherEvery: 5),
          ],
        ),
      ),
      exposingFilter: 'R',
    );
    expect(every, 5);
  });

  test(
      'before a run, a loaded smart exposure whose plans have no cadence '
      'does not dither, whatever the app says', () async {
    final smart = SmartExposureNode(
      id: 'lr',
      parentId: 'root',
      plans: const [
        FilterPlan(filterName: 'L', count: 20),
        FilterPlan(filterName: 'R', count: 10),
      ],
    );
    final root = InstructionSetNode(id: 'root', childIds: const ['lr']);
    final container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith(_AppDitherEvery3.new),
        nightActiveStepProvider.overrideWithValue(null),
        nightPlanTreeProvider.overrideWithValue(
          buildNightPlanTree(
            Sequence.create(
              name: 'LR',
              rootNodeId: 'root',
              nodes: {root.id: root, smart.id: smart},
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.future);
    expect(container.read(nightDitherEveryProvider), isNull);
  });

  test('a running dark step does not dither', () async {
    final every = await _ditherEvery(
      _running(ExposureNode(frameType: FrameType.dark, ditherEvery: null)),
    );
    expect(every, isNull);
  });

  test('an exposure step without its own cadence takes the app\'s', () async {
    final every = await _ditherEvery(
      _running(ExposureNode(ditherEvery: null)),
    );
    expect(every, 3);
  });

  test('a running smart exposure dithers on its filter plans\' cadence',
      () async {
    final container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith(_NoAppDither.new),
        nightActiveStepProvider.overrideWithValue(
          NightPlanEntry(
            node: SmartExposureNode(
              id: 'lrgb',
              plans: const [
                FilterPlan(
                  filterName: 'L',
                  filterIndex: 0,
                  count: 40,
                  durationSecs: 120,
                  ditherEvery: 3,
                ),
                FilterPlan(
                  filterName: 'R',
                  filterIndex: 1,
                  count: 15,
                  durationSecs: 120,
                  ditherEvery: 3,
                ),
              ],
            ),
            depth: 1,
            multiplier: 1,
            openEnded: false,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.future);

    expect(container.read(nightDitherEveryProvider), 3);
  });
}
