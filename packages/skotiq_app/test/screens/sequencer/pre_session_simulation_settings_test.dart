import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/widgets/preflight_validation_dialog.dart';
import 'package:skotiq_app/screens/sequencer/widgets/visual_timeline.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_astro/skotiq_astro.dart' as planetarium;
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;

class _FakeValidator implements SequenceValidatorService {
  @override
  Future<ValidationResult> validate(Sequence sequence) async =>
      ValidationResult(issues: const [], validatedAt: DateTime(2026, 5, 21));

  @override
  ValidationResult validateSync(Sequence sequence) =>
      ValidationResult(issues: const [], validatedAt: DateTime(2026, 5, 21));
}

class _FakeSettingsNotifier extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState(
        latitude: 40,
        longitude: -75,
        // A horizon set for the property is the site's altitude floor.
        horizonProfileJson:
            '{"N":60,"NE":60,"E":60,"SE":60,"S":60,"SW":60,"W":60,"NW":60}',
      );
}

class _NoSiteSettingsNotifier extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

class _LowHorizonSettingsNotifier extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState(
        latitude: 40,
        longitude: -75,
      );
}

class _StoppedClock implements Clock {
  const _StoppedClock(this.at);
  final DateTime at;

  @override
  DateTime now() => at.toLocal();
  @override
  DateTime nowUtc() => at.toUtc();
  @override
  Duration get utcOffset => at.toLocal().timeZoneOffset;
  @override
  DateTime fromUtc(DateTime utc) => utc.toLocal();
}

/// The middle of a spring night at the test site (lat 40, lon -75): the
/// long-sequence target (RA 12 h, Dec +40) is near the zenith and the real
/// dawn, and so the "Park before dawn" cut-off, are hours away. The dark-window
/// tests set their own dawn five minutes after this instant.
final DateTime _midNight = DateTime.utc(2026, 3, 21, 5);

class _SeedingNotifier extends CurrentSequenceNotifier {
  _SeedingNotifier(Ref ref) : super(ref: ref) {
    loadSequence(_sequence(), discardUnsaved: true);
  }
}

class _CustomSequenceNotifier extends CurrentSequenceNotifier {
  _CustomSequenceNotifier(Ref ref, Sequence seed) : super(ref: ref) {
    loadSequence(seed, discardUnsaved: true);
  }
}

Sequence _sequence() {
  final target = TargetHeaderNode(
    id: 'target-equator',
    name: 'Equator Target',
    targetName: 'Equator Target',
    raHours: 12,
    decDegrees: 0,
  );
  return Sequence.create(
    name: 'High Horizon Test',
    nodes: {target.id: target},
    rootNodeId: target.id,
  );
}

Sequence _longSequence() {
  final target = TargetHeaderNode(
    id: 'target-long',
    name: 'Long Target',
    targetName: 'Long Target',
    raHours: 12,
    decDegrees: 40,
  );
  final exposure = ExposureNode(
    id: 'exp-long',
    name: 'Long Exposure',
    parentId: target.id,
    durationSecs: 300,
    count: 10,
  );
  return Sequence.create(
    name: 'Dark Window Test',
    nodes: {
      target.id: target.copyWith(childIds: [exposure.id]),
      exposure.id: exposure,
    },
    rootNodeId: target.id,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('timeline simulation uses the site horizon', () async {
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        // The overhead model these surfaces bill against. Overridden so the
        // simulation does not reach through SequencerDefaultsNotifier into the
        // settings DAO, which has no path_provider under flutter_test.
        sequencerOverheadConfigProvider.overrideWithValue(
          const SequenceOverheadConfig(),
        ),
        currentSequenceProvider.overrideWith(_SeedingNotifier.new),
        appSettingsProvider.overrideWith(_FakeSettingsNotifier.new),
      ],
    );
    addTearDown(container.dispose);

    await container.read(appSettingsProvider.future);
    final simulation = container.read(sequenceTimelineProvider);

    expect(simulation, isNotNull);
    expect(simulation!.hasBlockingIssues, isTrue);
    expect(
      simulation.issues.map((issue) => issue.message),
      contains(contains('never rises above')),
    );
  });

  test('after midnight the dark window is the night in progress', () async {
    final at = DateTime.utc(2026, 11, 16, 8, 8);
    final container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith(_LowHorizonSettingsNotifier.new),
        clockProvider.overrideWithValue(_StoppedClock(at)),
      ],
    );
    addTearDown(container.dispose);

    await container.read(appSettingsProvider.future);
    final night = container.read(preSessionTwilightTimesProvider);

    expect(night?.astronomicalDusk?.isBefore(at), isTrue);
    expect(night?.astronomicalDawn?.isAfter(at), isTrue);
  });

  testWidgets('preflight simulation uses the site horizon', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          // The overhead model these surfaces bill against. Overridden so the
          // simulation does not reach through SequencerDefaultsNotifier into the
          // settings DAO, which has no path_provider under flutter_test.
          sequencerOverheadConfigProvider.overrideWithValue(
            const SequenceOverheadConfig(),
          ),
          currentSequenceProvider.overrideWith(_SeedingNotifier.new),
          appSettingsProvider.overrideWith(_FakeSettingsNotifier.new),
          sequenceValidatorProvider.overrideWith((ref) => _FakeValidator()),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: PreFlightValidationDialog(onStartSequence: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('never rises above'), findsOneWidget);
  });

  testWidgets('with no simulation the verdict does not claim every check',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          sequencerOverheadConfigProvider.overrideWithValue(
            const SequenceOverheadConfig(),
          ),
          currentSequenceProvider.overrideWith(_SeedingNotifier.new),
          appSettingsProvider.overrideWith(_NoSiteSettingsNotifier.new),
          sequenceValidatorProvider.overrideWith((ref) => _FakeValidator()),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: PreFlightValidationDialog(onStartSequence: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('All checks passed', findRichText: true), findsNothing);
    expect(
      find.text('Checks passed; the run was not simulated', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('The sequence is ready to run.'), findsNothing);
  });

  testWidgets('visual timeline surfaces simulation issues without segments',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          // The overhead model these surfaces bill against. Overridden so the
          // simulation does not reach through SequencerDefaultsNotifier into the
          // settings DAO, which has no path_provider under flutter_test.
          sequencerOverheadConfigProvider.overrideWithValue(
            const SequenceOverheadConfig(),
          ),
          currentSequenceProvider.overrideWith(_SeedingNotifier.new),
          appSettingsProvider.overrideWith(_FakeSettingsNotifier.new),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: VisualTimeline(colors: SkotiqColors.dark),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('never rises above'), findsOneWidget);
    expect(find.text('No timeline data available'), findsNothing);
  });

  testWidgets('preflight simulation blocking issues disable sequence start',
      (tester) async {
    var started = false;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          // The overhead model these surfaces bill against. Overridden so the
          // simulation does not reach through SequencerDefaultsNotifier into the
          // settings DAO, which has no path_provider under flutter_test.
          sequencerOverheadConfigProvider.overrideWithValue(
            const SequenceOverheadConfig(),
          ),
          currentSequenceProvider.overrideWith(_SeedingNotifier.new),
          appSettingsProvider.overrideWith(_FakeSettingsNotifier.new),
          sequenceValidatorProvider.overrideWith((ref) => _FakeValidator()),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: PreFlightValidationDialog(
              onStartSequence: () => started = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('never rises above'), findsOneWidget);
    // The verdict is one `SkotiqBanner`, whose title lives in a
    // `Text.rich` span rather than in a `Text.data`.
    expect(find.text('Cannot start', findRichText: true), findsOneWidget);
    expect(find.text('All checks passed', findRichText: true), findsNothing);

    final start = find.widgetWithText(SkotiqButton, 'Start sequence');
    expect(start, findsOneWidget);
    expect(tester.widget<SkotiqButton>(start).onPressed, isNull);
    expect(started, isFalse);
  });

  test('timeline simulation warns when plan overruns dark window', () async {
    final dawn = _midNight.add(const Duration(minutes: 5));
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        // The overhead model these surfaces bill against. Overridden so the
        // simulation does not reach through SequencerDefaultsNotifier into the
        // settings DAO, which has no path_provider under flutter_test.
        sequencerOverheadConfigProvider.overrideWithValue(
          const SequenceOverheadConfig(),
        ),
        currentSequenceProvider.overrideWith(
          (ref) => _CustomSequenceNotifier(ref, _longSequence()),
        ),
        appSettingsProvider.overrideWith(_LowHorizonSettingsNotifier.new),
        preSessionTwilightTimesProvider.overrideWithValue(
          planetarium.TwilightTimes(astronomicalDawn: dawn),
        ),
        clockProvider.overrideWithValue(_StoppedClock(_midNight)),
      ],
    );
    addTearDown(container.dispose);

    await container.read(appSettingsProvider.future);
    final simulation = container.read(sequenceTimelineProvider);

    expect(simulation, isNotNull);
    expect(
      simulation!.issues.map((issue) => issue.message),
      contains(contains('dark window')),
    );
  });

  testWidgets('preflight simulation warns when plan overruns dark window',
      (tester) async {
    final dawn = _midNight.add(const Duration(minutes: 5));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          // The overhead model these surfaces bill against. Overridden so the
          // simulation does not reach through SequencerDefaultsNotifier into the
          // settings DAO, which has no path_provider under flutter_test.
          sequencerOverheadConfigProvider.overrideWithValue(
            const SequenceOverheadConfig(),
          ),
          currentSequenceProvider.overrideWith(
            (ref) => _CustomSequenceNotifier(ref, _longSequence()),
          ),
          appSettingsProvider.overrideWith(_LowHorizonSettingsNotifier.new),
          sequenceValidatorProvider.overrideWith((ref) => _FakeValidator()),
          preSessionTwilightTimesProvider.overrideWithValue(
            planetarium.TwilightTimes(astronomicalDawn: dawn),
          ),
          clockProvider.overrideWithValue(_StoppedClock(_midNight)),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: PreFlightValidationDialog(
              onStartSequence: () {},
              simulationStart: _midNight,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('dark window'), findsOneWidget);
  });
}
