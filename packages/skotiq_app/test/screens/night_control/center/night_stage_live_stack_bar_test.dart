// Field test 2026-12-16 (findings 31 and 34): Tonight's live stack read
// "8 frames, 24s" while every 30 s frame was thrown away, and its controls
// were five floating pieces. The bar says how many of the frames tried were
// stacked and why the last one was not, from the stack's own stats so a
// linked client shows the same, and how old the flats in use are (finding 33).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/night_control/center/night_stage_live_stack_bar.dart';
import 'package:skotiq_app/services/live_stack_color_provider.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

const _reason = 'Insufficient star matches for alignment: 3 matched, '
    '5 required';

FilterStackSnapshot _slot(
  String key, {
  required int stacked,
  required int attempted,
  double seconds = 3,
  double residual = 1.11,
  String? reason,
  DateTime? rejectedAt,
  FlatReference? flat,
  int skipped = 0,
}) =>
    FilterStackSnapshot(
      filterKey: key,
      stats: LiveStackingStats(
        stackedFrameCount: stacked,
        totalFramesAttempted: attempted,
        rejectedAlignmentFailures: attempted - stacked,
        avgAlignmentResidual: residual,
        totalIntegrationSecs: stacked * seconds,
        flat: flat,
      ),
      previewData: Uint16List(16),
      previewWidth: 4,
      previewHeight: 4,
      lastRejectReason: reason,
      lastRejectedAt: rejectedAt,
      skippedFrames: skipped,
    );

/// The night's Ha master flat, taken 38 days before the light.
final _flat = FlatReference(
  path: '/data/Flats/master_flat_Ha.fits',
  takenFrom: DateTime.utc(2026, 11, 9, 1),
  takenTo: DateTime.utc(2026, 11, 9, 2),
  lightTakenAt: DateTime.utc(2026, 12, 17, 3, 29),
);

LiveStackFrameEvent _event(String key, {required bool accepted}) =>
    LiveStackFrameEvent(
      sequenceIndex: 14,
      filterKey: key,
      sourceLabel: 'M42_${key}_2026-12-17_0012.fits',
      accepted: accepted,
      rejectionReason: accepted ? null : _reason,
      timestamp: DateTime.utc(2026, 12, 17, 3, 29),
    );

/// The night's Ha stack: eight 3 s frames joined, the six 30 s frames
/// after them turned away.
LiveStackingState _night({String selected = 'Ha'}) {
  final stacks = <String, FilterStackSnapshot>{
    'Ha': _slot(
      'Ha',
      stacked: 8,
      attempted: 14,
      reason: _reason,
      rejectedAt: DateTime.utc(2026, 12, 17, 3, 29),
      flat: _flat,
    ),
    'OIII': _slot('OIII', stacked: 3, attempted: 10),
    'R': _slot('R', stacked: 4, attempted: 4, seconds: 15),
    'G': _slot('G', stacked: 4, attempted: 4, seconds: 15),
    'B': _slot('B', stacked: 1, attempted: 1, seconds: 15),
  };
  final slot = stacks[selected]!;
  return LiveStackingState(
    status: LiveStackingStatus.running,
    isArmed: true,
    filterStacks: stacks,
    selectedFilterKey: selected,
    stats: slot.stats,
    previewData: slot.previewData,
    previewWidth: 4,
    previewHeight: 4,
    frameLog: <LiveStackFrameEvent>[
      _event('R', accepted: true),
      _event('Ha', accepted: false),
      _event('Ha', accepted: true),
    ],
  );
}

/// [_night] as a linked client holds it: stats from the host's JSON and no
/// frame log of its own.
LiveStackingState _linkedNight() {
  final night = _night();
  final stacks = <String, FilterStackSnapshot>{
    for (final MapEntry(:key, :value) in night.filterStacks.entries)
      key: FilterStackSnapshot(
        filterKey: key,
        stats: LiveStackingStats.fromJson(
          jsonDecode(jsonEncode(value.stats.toJson())) as Map<String, dynamic>,
        ),
        lastRejectReason: value.stats.lastRejectReason,
        lastRejectedAt: value.stats.lastRejectedAt,
        previewData: value.previewData,
        previewWidth: 4,
        previewHeight: 4,
      ),
  };
  return LiveStackingState(
    status: LiveStackingStatus.running,
    isArmed: true,
    filterStacks: stacks,
    selectedFilterKey: 'Ha',
    stats: stacks['Ha']!.stats,
    previewData: stacks['Ha']!.previewData,
    previewWidth: 4,
    previewHeight: 4,
  );
}

class _Stack extends LiveStackingNotifier {
  _Stack(super.ref, LiveStackingState initial) {
    state = initial;
  }

  @override
  void selectFilter(String filterKey) =>
      state = state.copyWith(selectedFilterKey: filterKey);
}

void main() {
  test('the viewed filter: frames stacked of those tried, and why not', () {
    final tally = LiveStackTally.of(_night(), const LiveStackColorChoice());
    expect(tally.countText, '8 of 14 stacked');
    expect(tally.rejected, 6);
    expect(tally.integrationSecs, 24);
    expect(tally.residualPx, 1.11);
    expect(tally.lastRejectReason, _reason);
    expect(tally.flatText, 'flats 38 d old');
  });

  test('frames a quality gate kept from the stack count as left out', () {
    const gate = 'Skipped by star-count gate: 45 stars < 200 required';
    final night = _night();
    final stack = night.copyWith(
      filterStacks: {
        ...night.filterStacks,
        'Ha': _slot('Ha',
            stacked: 56,
            attempted: 56,
            skipped: 3,
            reason: gate,
            rejectedAt: DateTime.utc(2026, 12, 17, 4)),
      },
    );
    final tally = LiveStackTally.of(stack, const LiveStackColorChoice());
    expect(tally.countText, '56 of 59 stacked');
    expect(tally.rejected, 3);
    expect(tally.lastRejectReason, gate);
  });

  test('a linked client reads the reason and the flat from the stats', () {
    final tally =
        LiveStackTally.of(_linkedNight(), const LiveStackColorChoice());
    expect(tally.lastRejectReason, _reason);
    expect(tally.flat?.fileName, 'master_flat_Ha.fits');
    expect(tally.flatText, 'flats 38 d old');
  });

  test('a color view shows the newest reason of its stacks', () {
    final night = _night();
    final stacks = Map<String, FilterStackSnapshot>.of(night.filterStacks)
      ..['R'] = _slot('R',
          stacked: 4,
          attempted: 5,
          seconds: 15,
          reason: 'older',
          rejectedAt: DateTime.utc(2026, 12, 17, 2))
      ..['G'] = _slot('G',
          stacked: 4,
          attempted: 5,
          seconds: 15,
          reason: 'newer',
          rejectedAt: DateTime.utc(2026, 12, 17, 3));
    final tally = LiveStackTally.of(
      night.copyWith(filterStacks: stacks),
      const LiveStackColorChoice(mode: LiveStackViewMode.rgb),
    );
    expect(tally.lastRejectReason, 'newer');
  });

  test('flats taken the night of the light, or after it, are not old', () {
    final sameNight = FlatReference(
      path: 'f.fits',
      takenFrom: DateTime.utc(2026, 12, 17, 1),
      takenTo: DateTime.utc(2026, 12, 17, 9),
      lightTakenAt: DateTime.utc(2026, 12, 17, 3),
    );
    expect(flatAge(sameNight), Duration.zero);
    final after = FlatReference(
      path: 'f.fits',
      takenFrom: DateTime.utc(2026, 12, 18),
      takenTo: DateTime.utc(2026, 12, 18),
      lightTakenAt: DateTime.utc(2026, 12, 17, 3),
    );
    expect(flatAge(after), Duration.zero);
  });

  test('a color view adds up the stacks it combines', () {
    final tally = LiveStackTally.of(
      _night(),
      const LiveStackColorChoice(mode: LiveStackViewMode.rgb),
    );
    expect(tally.countText, '9 of 9 stacked');
    expect(tally.rejected, 0);
    expect(tally.residualPx, isNull);
    expect(tally.lastRejectReason, isNull);
  });

  test('RGB is offered with R, G and B; SHO waits for SII', () {
    expect(
      liveStackColorModesAvailable(_night(), LiveStackViewMode.single),
      <LiveStackViewMode>[LiveStackViewMode.rgb],
    );
  });

  for (final width in <double>[900, 400]) {
    testWidgets('one bar at $width px: switch, counts, rejects, one menu',
        (tester) async {
      tester.view.physicalSize = Size(width, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            liveStackingProvider.overrideWith((ref) => _Stack(ref, _night())),
            isRemoteClientProvider.overrideWithValue(false),
          ],
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: NightLiveStackBar(onOpenDarkroom: () {}, opening: false),
              ),
            ),
          ),
        ),
      );
      final bar = find.byKey(const ValueKey('night_live_stack_bar'));
      for (final label in <String>['Ha', 'OIII', 'R', 'G', 'B', 'RGB']) {
        expect(find.descendant(of: bar, matching: find.text(label)),
            findsOneWidget);
      }
      expect(find.textContaining('8 of 14 stacked'), findsOneWidget);
      expect(find.textContaining('residual'), findsOneWidget);
      expect(find.text('6 rejected  ·  last: $_reason'), findsOneWidget);
      expect(
          find.byKey(const ValueKey('night_live_stack_menu')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.descendant(of: bar, matching: find.text('OIII')));
      await tester.pump();
      expect(find.textContaining('3 of 10 stacked'), findsOneWidget);
    });
  }

  for (final width in <double>[900, 400]) {
    testWidgets('a linked client at $width px shows the reason and flat age',
        (tester) async {
      tester.view.physicalSize = Size(width, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            liveStackingProvider
                .overrideWith((ref) => _Stack(ref, _linkedNight())),
            isRemoteClientProvider.overrideWithValue(true),
          ],
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: NightLiveStackBar(onOpenDarkroom: () {}, opening: false),
              ),
            ),
          ),
        ),
      );
      expect(find.text('6 rejected  ·  last: $_reason'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('night_live_stack_menu')));
      await tester.pumpAndSettle();
      expect(find.text('Flats 38 d old'), findsOneWidget);
      expect(find.text('master_flat_Ha.fits'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
