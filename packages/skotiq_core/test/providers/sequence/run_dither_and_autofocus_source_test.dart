// Which stored rows a run's dither, settle and autofocus come from. The
// Guiding page's settle rows and the sequencer's dither rows used to hold the
// same settings with different defaults; a run read the sequencer's. These
// pins hold that value through the fold into one source.

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

import '../../mocks/mock_backend.dart';

class _Backend extends MockBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation) ?? Future<void>.value();
}

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

class _FixedSettingsNotifier extends AppSettingsNotifier {
  _FixedSettingsNotifier(this._state);
  final AppSettingsState _state;

  @override
  Future<AppSettingsState> build() async => _state;
}

/// What the Guiding page held before the fold, set apart from every
/// sequencer row so a reading of the wrong store shows.
const _guidingPage = AppSettingsState(
  ditherScale: 'Large',
  ditherRaOnly: false,
  settleThreshold: 2.5,
  settleTime: 11,
  settleTimeout: 61,
);

void main() {
  late SkotiqDatabase db;
  late ProviderContainer container;

  Future<void> start(Map<String, String> rows) async {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    await db.settingsDao.setSettings(rows);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        backendProvider.overrideWith(
          (ref) => _TestBackendNotifier(ref, _Backend()),
        ),
        appSettingsProvider.overrideWith(
          () => _FixedSettingsNotifier(_guidingPage),
        ),
        isRemoteClientProvider.overrideWithValue(false),
      ],
    );
    container.read(runConfigSyncProvider);
    await container.read(appSettingsProvider.future);
    await container.read(sequencerDefaultsProvider.notifier).ensureLoaded();
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  tearDown(() async {
    container.dispose();
    await Future<void>.delayed(Duration.zero);
    await db.close();
  });

  Map<String, Object?> runDither() =>
      container.read(runConfigSyncProvider).build()['dither']!
          as Map<String, Object?>;

  DitherNode paletteDither() =>
      container
              .read(nodePaletteProvider)
              .expand((category) => category.items)
              .singleWhere((item) => item.name == 'Dither')
              .createNode()
          as DitherNode;

  Map<String, Object?> sentNode(SequenceNode child) {
    final json = container
        .read(sequenceExecutorProvider)
        .sequenceToJsonForTest(
          Sequence.create(
            id: 'seq',
            name: 'pin',
            rootNodeId: 'root',
            nodes: {
              'root': TargetHeaderNode(
                id: 'root',
                name: 'Target',
                targetName: 'M31',
                raHours: 0.7,
                decDegrees: 41.3,
                childIds: [child.id],
              ),
              child.id: child,
            },
          ),
        );
    final nodes =
        (jsonDecode(json) as Map<String, dynamic>)['nodes'] as List<dynamic>;
    return (nodes.cast<Map<String, dynamic>>().singleWhere(
              (node) => node['id'] == child.id,
            )['node_type']
            as Map<String, dynamic>)
        .cast<String, Object?>();
  }

  Map<String, Object?> sentExposure() => sentNode(
    ExposureNode(id: 'exp', parentId: 'root', durationSecs: 60, count: 5),
  );

  test('with no rows stored a run dithers 5 px and settles 1.5 px for '
      '30 s within 120 s', () async {
    await start(const {});
    expect(runDither(), {
      'pixels': 5.0,
      'settle_pixels': 1.5,
      'settle_time': 30.0,
      'settle_timeout': 120.0,
      'ra_only': false,
    });
    final node = paletteDither();
    expect(
      [
        node.pixels,
        node.settlePixels,
        node.settleTime,
        node.settleTimeout,
        node.raOnly,
      ],
      [5.0, 1.5, 30.0, 120.0, false],
    );
    final exposure = sentExposure();
    expect(
      [
        exposure['dither_pixels'],
        exposure['dither_settle_pixels'],
        exposure['dither_settle_time'],
        exposure['dither_settle_timeout'],
        exposure['dither_ra_only'],
      ],
      [5.0, 1.5, 30.0, 120.0, false],
    );
  });

  test('stored sequencer dither rows are what a run uses, values the Guiding '
      "page's rows could not hold included", () async {
    await start(const {
      'sequencer_dither_pixels': '3.0',
      'sequencer_dither_settle_pixels': '0.8',
      'sequencer_dither_settle_time': '90.0',
      'sequencer_dither_settle_timeout': '300.0',
      'sequencer_dither_ra_only': 'true',
    });
    expect(runDither(), {
      'pixels': 3.0,
      'settle_pixels': 0.8,
      'settle_time': 90.0,
      'settle_timeout': 300.0,
      'ra_only': true,
    });
    final node = paletteDither();
    expect(
      [
        node.pixels,
        node.settlePixels,
        node.settleTime,
        node.settleTimeout,
        node.raOnly,
      ],
      [3.0, 0.8, 90.0, 300.0, true],
    );
    final exposure = sentExposure();
    expect(
      [
        exposure['dither_pixels'],
        exposure['dither_settle_pixels'],
        exposure['dither_settle_time'],
        exposure['dither_settle_timeout'],
        exposure['dither_ra_only'],
      ],
      [3.0, 0.8, 90.0, 300.0, true],
    );
  });

  test(
    'a meridian flip re-locks guiding on the sequencer settle rows',
    () async {
      await start(const {
        'sequencer_dither_settle_pixels': '0.8',
        'sequencer_dither_settle_time': '90.0',
        'sequencer_dither_settle_timeout': '300.0',
      });
      final flip = sentNode(MeridianFlipNode(id: 'flip', parentId: 'root'));
      expect(
        [
          flip['guider_settle_pixels'],
          flip['guider_settle_time'],
          flip['guider_settle_timeout'],
        ],
        [0.8, 90.0, 300.0],
      );
    },
  );

  test(
    'a freshly dropped Autofocus step runs the Autofocus settings sweep',
    () async {
      await start(const {});
      final node =
          container
                  .read(nodePaletteProvider)
                  .expand((category) => category.items)
                  .singleWhere((item) => item.name == 'Autofocus')
                  .createNode()
              as AutofocusNode;
      expect(node.useSettingsDefaults, isTrue);
      final settings = container.read(autofocusSettingsProvider);
      expect(
        [node.stepSize, node.stepsOut, node.exposureDuration],
        [settings.stepSize, settings.initialOffsetSteps, settings.exposureTime],
        reason: 'the new step shows the sweep it runs',
      );
      final run = AutofocusRun.ofNode(settings, node);
      expect(
        [run.stepSize, run.stepsOut, run.exposureSecs],
        [settings.stepSize, settings.initialOffsetSteps, settings.exposureTime],
      );
      expect([settings.stepSize, settings.initialOffsetSteps], [50, 4]);
      expect(settings.exposureTime, 4.0);
    },
  );
}
