// The region "deepening over time" curve painted
// `SkotiqChartColors.seriesBlue` raw: #6B95B8, a solid blue line and area
// fill, on a card whose every other pixel was red. Red night is a WAVELENGTH
// constraint, so a blue line is not merely off-palette — it undoes the dark
// adaptation the mode exists to protect. Same defect the Analytics session
// charts had, in a second copy of the same growth-chart shape.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/discover/your_sky/widgets/atlas_growth_curve.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// Fraction of the emitted channel energy carried by red.
double _redShare(Color c) {
  final total = c.r + c.g + c.b;
  return total == 0 ? 1.0 : c.r / total;
}

void _expectRedNightSafe(Color c, String what) {
  expect(c.g, lessThanOrEqualTo(c.r),
      reason: '$what emits more green than red');
  expect(c.b, lessThanOrEqualTo(c.r), reason: '$what emits more blue than red');
  expect(_redShare(c), greaterThan(0.5),
      reason: '$what does not keep red dominant');
}

/// Four folds of a region, so the curve clears its two-point placeholder.
AtlasGrowthCurve _curve() {
  final points = List.generate(
    4,
    (i) => AtlasGrowthPoint(
      label: '2026-07-1$i',
      framesAdded: 20,
      secondsAdded: 2400,
      cumulativeFrames: 20 * (i + 1),
      cumulativeSeconds: 2400.0 * (i + 1),
      contributor: 'local',
    ),
  );
  return AtlasGrowthCurve(
    points: points,
    totalFrames: 80,
    totalSeconds: 9600,
  );
}

Widget _panel(ThemeData theme) => MaterialApp(
      theme: theme,
      home: Scaffold(
        body: SingleChildScrollView(
          child: AtlasGrowthCurvePanel(curve: _curve()),
        ),
      ),
    );

/// A canvas that keeps the color of every path and circle it is asked to
/// draw: what the growth chart actually puts on screen.
class _InkCanvas implements Canvas {
  final List<Paint> paths = <Paint>[];
  final List<Color> circles = <Color>[];

  @override
  void drawPath(Path path, Paint paint) => paths.add(paint);

  @override
  void drawCircle(Offset c, double radius, Paint paint) =>
      circles.add(paint.color);

  @override
  void noSuchMethod(Invocation invocation) {}
}

_InkCanvas _painted(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(
    find
        .descendant(
          of: find.byType(SkotiqChart),
          matching: find.byType(CustomPaint),
        )
        .first,
  );
  final canvas = _InkCanvas();
  paint.painter!.paint(canvas, const Size(600, 170));
  return canvas;
}

/// The line: the widest stroked path.
Color _line(_InkCanvas canvas) => canvas.paths
    .where((p) => p.style == PaintingStyle.stroke)
    .reduce((a, b) => a.strokeWidth >= b.strokeWidth ? a : b)
    .color;

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.instance.platformDispatcher.views.first
        .physicalSize = const Size(1200, 1600);
    TestWidgetsFlutterBinding
        .instance.platformDispatcher.views.first.devicePixelRatio = 1;
  });

  tearDown(() {
    TestWidgetsFlutterBinding.instance.platformDispatcher.views.first
        .resetPhysicalSize();
    TestWidgetsFlutterBinding.instance.platformDispatcher.views.first
        .resetDevicePixelRatio();
  });

  testWidgets('red night draws the atlas growth line from the remap',
      (tester) async {
    await tester.pumpWidget(_panel(SkotiqTheme.redNight));
    await tester.pump();

    final canvas = _painted(tester);
    final line = _line(canvas);
    expect(
      line.toARGB32(),
      SkotiqChartColors.forTheme(
              SkotiqChartColors.seriesBlue, SkotiqColors.redNight)
          .toARGB32(),
      reason: 'the atlas growth line does not route through forTheme',
    );
    // The exact color the finding measured on screen must be gone.
    expect(line.toARGB32(), isNot(SkotiqChartColors.seriesBlue.toARGB32()));
    _expectRedNightSafe(line, 'atlas growth line');

    final fills = canvas.paths.where((p) => p.style == PaintingStyle.fill);
    expect(fills, isNotEmpty);
    for (final fill in fills) {
      _expectRedNightSafe(fill.color, 'atlas growth area fill');
    }
    expect(canvas.circles, isNotEmpty);
    for (final dot in canvas.circles) {
      _expectRedNightSafe(dot, 'atlas growth night dot');
    }
  });

  testWidgets('dark keeps the named series hue exactly', (tester) async {
    await tester.pumpWidget(_panel(SkotiqTheme.dark));
    await tester.pump();

    expect(_line(_painted(tester)).toARGB32(),
        SkotiqChartColors.seriesBlue.toARGB32(),
        reason: 'the remap must be the identity outside red night');
  });
}
