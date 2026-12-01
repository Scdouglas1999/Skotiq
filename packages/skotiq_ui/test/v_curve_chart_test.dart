// The promoted V-curve chart has to draw TWO curves on shared axes, because
// the focuser-backlash measurement IS the horizontal gap between their fitted
// vertices. Two independently scaled charts, or one merged point list, would
// each destroy the only thing worth looking at.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// A canvas that records what a painter asked for, so the test can assert on
/// marks rather than on pixels.
class _RecordingCanvas implements Canvas {
  final List<Offset> circles = <Offset>[];
  final List<double> circleRadii = <double>[];
  final List<(Offset, Offset, Color)> lines = <(Offset, Offset, Color)>[];
  int paths = 0;

  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    circles.add(c);
    circleRadii.add(radius);
  }

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) =>
      lines.add((p1, p2, paint.color));

  @override
  void drawPath(Path path, Paint paint) => paths++;

  @override
  void noSuchMethod(Invocation invocation) {}
}

// The owner's ZWO EAF near position 6600 on 2026-09-14: the from-below scan
// fitted 6620, the from-above scan 6515. 105 steps.
const _belowPoints = <VCurveSample>[
  VCurveSample(position: 6500, hfr: 5.1),
  VCurveSample(position: 6560, hfr: 3.4),
  VCurveSample(position: 6620, hfr: 2.1),
  VCurveSample(position: 6680, hfr: 3.6),
  VCurveSample(position: 6740, hfr: 5.3),
];
const _abovePoints = <VCurveSample>[
  VCurveSample(position: 6740, hfr: 5.6),
  VCurveSample(position: 6680, hfr: 4.0),
  VCurveSample(position: 6620, hfr: 2.6),
  VCurveSample(position: 6560, hfr: 2.3),
  VCurveSample(position: 6500, hfr: 3.9),
];

VCurveChart _twoCurves({bool guides = true, List<VCurveSample>? below}) =>
    VCurveChart(
      series: [
        VCurveSeries(
          points: below ?? _belowPoints,
          color: SkotiqChartColors.seriesBlue,
          label: 'From below',
          vertexPosition: 6620,
          showVertexGuide: guides,
        ),
        VCurveSeries(
          points: _abovePoints,
          color: SkotiqChartColors.seriesAmber,
          label: 'From above',
          vertexPosition: 6515,
          showVertexGuide: guides,
        ),
      ],
    );

const _size = Size(600, 240);

Future<CustomPainter?> _painterOf(
  WidgetTester tester,
  VCurveChart chart,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: SkotiqTheme.dark,
      home: Scaffold(
        body: SizedBox(width: _size.width, height: _size.height, child: chart),
      ),
    ),
  );
  final paints = find.descendant(
    of: find.byType(VCurveChart),
    matching: find.byType(CustomPaint),
  );
  if (paints.evaluate().isEmpty) return null;
  return tester.widget<CustomPaint>(paints.first).painter;
}

Future<_RecordingCanvas> _paint(WidgetTester tester, VCurveChart chart) async {
  final canvas = _RecordingCanvas();
  (await _painterOf(tester, chart))!.paint(canvas, _size);
  return canvas;
}

/// The vertex guide of the from-above series: its color at 45 %.
bool _isAboveGuide((Offset, Offset, Color) line) =>
    line.$1.dx == line.$2.dx &&
    line.$3.toARGB32() ==
        SkotiqChartColors.seriesAmber.withValues(alpha: 0.45).toARGB32();

void main() {
  group('VCurveChart drawing', () {
    testWidgets('draws a line per series', (tester) async {
      // Two polylines plus the diamond marking the 6515 vertex, which falls
      // between samples.
      expect((await _paint(tester, _twoCurves())).paths, 3);
      expect((await _paint(tester, _twoCurves(guides: false))).paths, 2);
    });

    testWidgets('draws every sample of both series', (tester) async {
      final canvas = await _paint(tester, _twoCurves());
      // Five samples each; the 6620 sample of the from-below scan is its
      // vertex, so it is drawn as a filled dot plus a ring.
      expect(
        canvas.circles.length,
        _belowPoints.length + _abovePoints.length + 1,
      );
    });

    testWidgets('marks a vertex that lands on a sample with a ring', (
      tester,
    ) async {
      final canvas = await _paint(tester, _twoCurves());
      expect(canvas.circleRadii, contains(8.0));
    });

    testWidgets('marks an off-sample vertex with a full-height guide', (
      tester,
    ) async {
      final canvas = await _paint(tester, _twoCurves());
      // 6515 is between samples, so it gets a vertical guide rather than a
      // ringed data point: nothing was ever exposed at 6515.
      expect(canvas.lines.where(_isAboveGuide), hasLength(1));
    });

    testWidgets('leaves an off-sample vertex unmarked when guides are off '
        '(the autofocus overlay rendering)', (tester) async {
      final canvas = await _paint(tester, _twoCurves(guides: false));
      expect(canvas.lines.where(_isAboveGuide), isEmpty);
    });

    testWidgets('places the two vertices apart, in scan order', (tester) async {
      final canvas = await _paint(tester, _twoCurves());
      final guide = canvas.lines.firstWhere(_isAboveGuide);
      // The ringed 6620 sample sits right of the 6515 guide: the backlash is
      // the gap, and a chart that collapsed it would hide the measurement.
      final ringIndex = canvas.circleRadii.indexOf(8.0);
      expect(canvas.circles[ringIndex].dx, greaterThan(guide.$1.dx));
    });

    testWidgets('paints nothing when no series has a point', (tester) async {
      final painter = await _painterOf(
        tester,
        const VCurveChart(
          series: [VCurveSeries(points: [], color: Colors.white)],
        ),
      );
      expect(painter, isNull);
    });

    testWidgets('repaints when a scan gains a point or a vertex arrives', (
      tester,
    ) async {
      final one = (await _painterOf(tester, _twoCurves()))!;
      expect(
        (await _painterOf(tester, _twoCurves()))!.shouldRepaint(one),
        isFalse,
      );
      final grown = await _painterOf(
        tester,
        _twoCurves(
          below: const [..._belowPoints, VCurveSample(position: 6800, hfr: 7)],
        ),
      );
      expect(grown!.shouldRepaint(one), isTrue);
    });
  });

  group('VCurveChart', () {
    testWidgets('describes both series to assistive technology', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: SizedBox(
              width: 600,
              height: 240,
              child: VCurveChart(
                series: [
                  VCurveSeries(
                    points: _belowPoints,
                    color: SkotiqChartColors.seriesBlue,
                    label: 'From below',
                    vertexPosition: 6620,
                  ),
                  VCurveSeries(
                    points: _abovePoints,
                    color: SkotiqChartColors.seriesAmber,
                    label: 'From above',
                    vertexPosition: 6515,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final semantics = tester.getSemantics(find.byType(VCurveChart));
      expect(
        semantics.label,
        contains('From below: 5 points, optimum at 6620'),
      );
      expect(
        semantics.label,
        contains('From above: 5 points, optimum at 6515'),
      );
    });
  });
}
