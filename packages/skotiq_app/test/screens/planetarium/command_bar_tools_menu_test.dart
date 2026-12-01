// The planetarium Tools menu offers projection (on a phone) and render
// quality as rows that open their own choices in a second menu, and the bar's
// projection button opens the same choices.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/planetarium/widgets/redesign/command_bar.dart';
import 'package:skotiq_planetarium/skotiq_planetarium.dart';

import '../../harness/pump_app_screen.dart';

Future<HarnessHandle> _pumpBar(WidgetTester tester, {required bool compact}) =>
    pumpAppScreen(
      tester,
      PlanetariumCommandBar(
        compact: compact,
        layersOpen: false,
        panelOpen: false,
        showFov: false,
        onToggleLayers: () {},
        onTogglePanel: () {},
        onOpenSearch: () {},
        onToggleFov: () {},
        onResetView: () {},
        onExportChart: () {},
      ),
      size: const Size(1400, 900),
      settle: false,
    );

Finder _barButton(String tooltip) => find.byWidgetPredicate(
      (w) => w is CommandBarIconButton && w.tooltip == tooltip,
      description: 'CommandBarIconButton("$tooltip")',
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('Tools > Render quality opens the tiers and applies one', (
    tester,
  ) async {
    final handle = await _pumpBar(tester, compact: false);
    await tester.pump();
    final before = handle.container.read(renderQualityProvider).quality;
    final target = before == RenderQuality.minimal
        ? RenderQuality.quality
        : RenderQuality.minimal;

    await tester.tap(_barButton('Tools'));
    await _settle(tester);
    await tester.tap(find.textContaining('Render quality: '));
    await _settle(tester);
    await tester.tap(
      find.text(target == RenderQuality.minimal ? 'Minimal' : 'Quality'),
    );
    await _settle(tester);

    expect(handle.container.read(renderQualityProvider).quality, target);
  });

  testWidgets('on a phone Tools > Projection opens the projections', (
    tester,
  ) async {
    final handle = await _pumpBar(tester, compact: true);
    await tester.pump();
    expect(
      handle.container.read(skyViewStateProvider).projection,
      isNot(SkyProjection.orthographic),
    );

    await tester.tap(_barButton('Tools'));
    await _settle(tester);
    await tester.tap(find.textContaining('Projection: '));
    await _settle(tester);
    await tester.tap(find.text('Orthographic'));
    await _settle(tester);

    expect(
      handle.container.read(skyViewStateProvider).projection,
      SkyProjection.orthographic,
    );
  });

  testWidgets('the bar projection button opens the same projections', (
    tester,
  ) async {
    final handle = await _pumpBar(tester, compact: false);
    await tester.pump();

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CommandBarIconButton && w.tooltip.startsWith('Projection:'),
      ),
    );
    await _settle(tester);
    await tester.tap(find.text('Equidistant'));
    await _settle(tester);

    expect(
      handle.container.read(skyViewStateProvider).projection,
      SkyProjection.azimuthalEquidistant,
    );
  });
}
