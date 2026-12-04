import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/services/live_stack_color_provider.dart';
import 'package:skotiq_app/widgets/live_stack/live_stack_color_view.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/mock_database.dart';

class _Session extends LiveStackingNotifier {
  _Session(super.ref);
  void channels(Iterable<String> keys, {int redVersion = 1}) {
    state = LiveStackingState(
      status: LiveStackingStatus.running,
      selectedFilterKey: 'B',
      filterStacks: {
        for (final key in keys)
          key: FilterStackSnapshot(
              filterKey: key,
              channels: 1,
              // A linked client has only announcements for the non-viewed slots.
              hostRevision: key == 'R' ? redVersion : 1,
              stats: const LiveStackingStats(stackedFrameCount: 1))
      },
    );
  }
}

StretchedPreviewFrame _frame(int v) => StretchedPreviewFrame(
    width: 1,
    height: 1,
    channels: 3,
    rgba: Uint8List.fromList([v, 30, 40, 255]));

void main() {
  test('presets recognize named filters without guessing ambiguous channels',
      () {
    const sho = LiveStackColorChoice(mode: LiveStackViewMode.sho);
    expect(sho.resolve(['Sulfur II', 'Baader H-alpha 7nm', 'Oxygen III']), (
      red: 'Sulfur II',
      green: 'Baader H-alpha 7nm',
      blue: 'Oxygen III',
      luminance: null
    ));
    expect(sho.resolve(['Ha 3nm', 'Ha 7nm', 'SII', 'OIII']).green, isNull);
    const hoo = LiveStackColorChoice(
        mode: LiveStackViewMode.custom,
        custom: (red: 'Ha 7nm', green: 'OIII', blue: 'OIII', luminance: null));
    expect(hoo.resolve(['Ha 3nm', 'Ha 7nm', 'OIII']), hoo.custom);
  });

  test(
      'live RGB waits for real sources, coalesces updates, and drops a superseded mapping',
      () async {
    final calls = <List<String?>>[];
    final responses = <Completer<StretchedPreviewFrame>>[];
    Future<StretchedPreviewFrame> render(
        {required String red,
        required String green,
        required String blue,
        String? luminance,
        required int maxDimension}) {
      expect(maxDimension, 1536);
      calls.add([red, green, blue, luminance]);
      responses.add(Completer<StretchedPreviewFrame>());
      return responses.last.future;
    }

    final box = ProviderContainer(overrides: [
      inMemoryDatabaseOverride(),
      liveStackingProvider.overrideWith(_Session.new),
      liveStackColorRendererProvider.overrideWithValue(render)
    ]);
    addTearDown(box.dispose);
    final session = box.read(liveStackingProvider.notifier) as _Session;
    session.channels(['R', 'G']);
    box.read(liveStackColorChoiceProvider.notifier).state =
        const LiveStackColorChoice(mode: LiveStackViewMode.rgb);
    final subscription = box.listen(liveStackColorImageProvider, (_, __) {},
        fireImmediately: true);
    addTearDown(subscription.close);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 240));
    expect(calls, isEmpty);
    session.channels(['R', 'G', 'B']);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 240));
    expect(calls, [
      ['R', 'G', 'B', null]
    ]);
    session.channels(['R', 'G', 'B'], redVersion: 2);
    session.channels(['R', 'G', 'B'], redVersion: 3);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 240));
    expect(calls, hasLength(1));
    responses.first.complete(_frame(10));
    await Future<void>.delayed(Duration.zero);
    expect(box.read(liveStackColorImageProvider).frame!.rgba.first, 10);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 240));
    expect(calls, hasLength(2));
    box.read(liveStackColorChoiceProvider.notifier).state =
        const LiveStackColorChoice(
            mode: LiveStackViewMode.custom,
            custom: (red: 'B', green: 'G', blue: 'R', luminance: null));
    expect(box.read(liveStackColorImageProvider).frame, isNull);
    responses[1].complete(_frame(20));
    await Future<void>.delayed(Duration.zero);
    expect(box.read(liveStackColorImageProvider).frame, isNull);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 240));
    expect(calls.last, ['B', 'G', 'R', null]);
    responses[2].complete(_frame(30));
    await Future<void>.delayed(Duration.zero);
    expect(box.read(liveStackColorImageProvider).frame!.rgba.first, 30);
    expect(box.read(liveStackingProvider).selectedFilterKey, 'B');
  });

  testWidgets(
      'view menu and per-channel selectors switch palettes and swap actual channels',
      (tester) async {
    final box = ProviderContainer(overrides: [
      inMemoryDatabaseOverride(),
      liveStackingProvider.overrideWith(_Session.new),
      liveStackColorRendererProvider.overrideWithValue((
              {required red,
              required green,
              required blue,
              luminance,
              required maxDimension}) async =>
          _frame(90))
    ]);
    addTearDown(box.dispose);
    (box.read(liveStackingProvider.notifier) as _Session)
        .channels(['R', 'G', 'B']);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: box,
        child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: const Scaffold(
                body: Column(children: [
              LiveStackColorControls(),
              Expanded(child: LiveStackColorCanvas()),
            ])))));
    await tester.tap(find.byKey(const ValueKey('live-stack-view')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('LRGB').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Waiting for L.'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey('live-stack-channel-luminance')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('None').last);
    await tester.pumpAndSettle();
    expect(box.read(liveStackColorChoiceProvider).custom,
        (red: 'R', green: 'G', blue: 'B', luminance: null));
    await tester.tap(find.byTooltip('Swap color channels'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Swap red and blue'));
    await tester.pumpAndSettle();
    expect(box.read(liveStackColorChoiceProvider).custom,
        (red: 'B', green: 'G', blue: 'R', luminance: null));
    await tester.tap(find.byKey(const ValueKey('live-stack-view')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Single filter').last);
    await tester.pumpAndSettle();
    expect(
        box.read(liveStackColorChoiceProvider).mode, LiveStackViewMode.single);
    expect(box.read(liveStackingProvider).selectedFilterKey, 'B');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
