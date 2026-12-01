import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// Records what a painter draws, so a test can look at the paths themselves.
class _RecordingCanvas implements Canvas {
  final paths = <(Path, Paint)>[];
  final circles = <(Offset, double, Paint)>[];
  final lines = <(Offset, Offset, Paint)>[];

  @override
  void drawPath(Path path, Paint paint) => paths.add((path, paint));

  @override
  void drawCircle(Offset c, double radius, Paint paint) =>
      circles.add((c, radius, paint));

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) =>
      lines.add((p1, p2, paint));

  @override
  void drawPoints(PointMode pointMode, List<Offset> points, Paint paint) {
    for (var i = 0; i + 1 < points.length; i += 2) {
      lines.add((points[i], points[i + 1], paint));
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

const _size = Size(240, 70);
const _colors = SkotiqColors.dark;
final _t0 = DateTime(2026, 10, 19, 22);

DateTime _min(int m) => _t0.add(Duration(minutes: m));

List<(DateTime, double?)> _points(List<double?> ys) => <(DateTime, double?)>[
  for (var i = 0; i < ys.length; i++) (_min(i), ys[i]),
];

SeriesChart _chart(
  List<SeriesChartLine> lines, {
  List<SeriesChartMarker> markers = const <SeriesChartMarker>[],
  List<SeriesChartHighlight> highlights = const <SeriesChartHighlight>[],
  DateTime? from,
  DateTime? to,
  double? zeroLineY,
}) => SeriesChart(
  lines: lines,
  markers: markers,
  highlights: highlights,
  from: from,
  to: to,
  zeroLineY: zeroLineY,
  semanticLabel: 'chart',
);

SeriesChartScale _scale(
  List<SeriesChartLine> lines, {
  List<SeriesChartHighlight> highlights = const <SeriesChartHighlight>[],
  DateTime? from,
  DateTime? to,
  double? zeroLineY,
}) => SeriesChartScale(
  lines: lines,
  highlights: highlights,
  from: from,
  to: to,
  zeroLineY: zeroLineY,
);

Widget _host(Widget child, {ThemeData? theme}) => MaterialApp(
  theme: theme ?? SkotiqTheme.dark,
  home: Scaffold(
    body: Center(child: SizedBox(width: 240, child: child)),
  ),
);

Future<CustomPainter> _painterOf(
  WidgetTester tester,
  SeriesChart chart, {
  ThemeData? theme,
}) async {
  await tester.pumpWidget(_host(chart, theme: theme));
  await tester.pumpAndSettle();
  return tester
      .widget<CustomPaint>(
        find
            .descendant(
              of: find.byType(SeriesChart),
              matching: find.byType(CustomPaint),
            )
            .first,
      )
      .painter!;
}

Future<_RecordingCanvas> _paint(
  WidgetTester tester,
  SeriesChart chart, {
  ThemeData? theme,
}) async {
  final painter = await _painterOf(tester, chart, theme: theme);
  final canvas = _RecordingCanvas();
  painter.paint(canvas, _size);
  return canvas;
}

Color _tone(SeriesChartTone tone, [SkotiqColors colors = _colors]) =>
    SkotiqChart.toneColor(tone, colors);

/// Paint stores its color as float32, so compare packed ARGB, not Color.==.
bool _same(Color a, Color b) => a.toARGB32() == b.toARGB32();

Iterable<(Path, Paint)> _pathsIn(_RecordingCanvas c, SeriesChartTone tone) =>
    c.paths.where((p) => _same(p.$2.color, _tone(tone)));

Iterable<(Offset, Offset, Paint)> _linesIn(
  _RecordingCanvas c,
  SeriesChartTone tone,
) => c.lines.where((p) => _same(p.$3.color, _tone(tone)));

const _top = ChartLayout.bareInset;
const _bottom = 70 - ChartLayout.bareInset;

void main() {
  group('SeriesChart gaps', () {
    testWidgets('a null y breaks the line into two runs', (tester) async {
      final canvas = await _paint(
        tester,
        _chart(<SeriesChartLine>[
          SeriesChartLine(
            points: _points(<double?>[1, 2, null, 3, 4]),
            tone: SeriesChartTone.primary,
          ),
        ]),
      );
      final line = _pathsIn(canvas, SeriesChartTone.primary).single.$1;
      final runs = line.computeMetrics().toList();
      expect(runs, hasLength(2), reason: 'the gap was bridged');
      // The second run starts at the 4th sample, not the 2nd.
      final secondStart = runs[1].getTangentForOffset(0)!.position;
      expect(secondStart.dx, closeTo(240 * 3 / 4, 0.01));
    });

    testWidgets('a point alone between gaps is drawn as a dot', (tester) async {
      final canvas = await _paint(
        tester,
        _chart(<SeriesChartLine>[
          SeriesChartLine(
            points: _points(<double?>[1, null, 2, null, 3]),
            tone: SeriesChartTone.tertiary,
          ),
        ]),
      );
      final line = _pathsIn(canvas, SeriesChartTone.tertiary).single.$1;
      expect(
        line.computeMetrics().where((m) => m.length > 0),
        isEmpty,
        reason: 'no two samples are adjacent, so nothing may be joined',
      );
      final dots = canvas.circles
          .where((c) => _same(c.$3.color, _tone(SeriesChartTone.tertiary)))
          .toList();
      expect(dots, hasLength(3));
      expect(dots.first.$2, SeriesChart.strokeWidth);
    });

    testWidgets('a line of nothing but gaps draws nothing and does not throw', (
      tester,
    ) async {
      final lines = <SeriesChartLine>[
        SeriesChartLine(
          points: _points(<double?>[null, null, null]),
          tone: SeriesChartTone.primary,
        ),
      ];
      expect(_scale(lines).valueRange(ChartValueAxis.left), isNull);
      final canvas = await _paint(tester, _chart(lines));
      expect(tester.takeException(), isNull);
      expect(canvas.circles, isEmpty);
      expect(
        _pathsIn(
          canvas,
          SeriesChartTone.primary,
        ).expand((p) => p.$1.computeMetrics()).where((m) => m.length > 0),
        isEmpty,
      );
    });

    testWidgets('no lines at all paints nothing', (tester) async {
      final canvas = await _paint(tester, _chart(const <SeriesChartLine>[]));
      expect(canvas.paths, isEmpty);
      expect(canvas.circles, isEmpty);
      expect(canvas.lines, isEmpty);
      expect(find.text('No data yet'), findsNothing);
    });
  });

  group('SeriesChart markers and highlights', () {
    testWidgets('a marker is a dashed vertical at its time', (tester) async {
      final canvas = await _paint(
        tester,
        _chart(
          <SeriesChartLine>[
            SeriesChartLine(
              points: _points(<double?>[1, 2, 3, 4, 5]),
              tone: SeriesChartTone.primary,
            ),
          ],
          markers: <SeriesChartMarker>[SeriesChartMarker(_min(2))],
        ),
      );
      final dashes = _linesIn(canvas, SeriesChartTone.muted).toList();
      expect(dashes.length, greaterThan(1), reason: 'drawn solid, not dashed');
      for (final (a, b, _) in dashes) {
        expect(a.dx, closeTo(120, 0.01));
        expect(b.dx, closeTo(120, 0.01));
        expect((b.dy - a.dy).abs(), lessThanOrEqualTo(3.001));
      }
      // Together the dashes span the chart's height.
      final top = dashes.map((d) => d.$1.dy).reduce(math.min);
      final bottom = dashes.map((d) => d.$2.dy).reduce(math.max);
      expect(top, 0);
      expect(bottom, greaterThan(70 - 3 - 1));
      expect(dashes.first.$3.strokeWidth, 1);
    });

    testWidgets('a marker in its own tone', (tester) async {
      final canvas = await _paint(
        tester,
        _chart(
          <SeriesChartLine>[
            SeriesChartLine(
              points: _points(<double?>[1, 2]),
              tone: SeriesChartTone.primary,
            ),
          ],
          markers: <SeriesChartMarker>[
            SeriesChartMarker(_min(1), tone: SeriesChartTone.secondary),
          ],
        ),
      );
      expect(_linesIn(canvas, SeriesChartTone.secondary), isNotEmpty);
    });

    testWidgets('a marker outside the time range is not drawn', (tester) async {
      final canvas = await _paint(
        tester,
        _chart(
          <SeriesChartLine>[
            SeriesChartLine(
              points: _points(<double?>[1, 2]),
              tone: SeriesChartTone.primary,
            ),
          ],
          markers: <SeriesChartMarker>[SeriesChartMarker(_min(30))],
        ),
      );
      expect(_linesIn(canvas, SeriesChartTone.muted), isEmpty);
    });

    testWidgets('a highlight is a dot on its point, in its tone', (
      tester,
    ) async {
      final canvas = await _paint(
        tester,
        _chart(
          <SeriesChartLine>[
            SeriesChartLine(
              points: _points(<double?>[1, 2, 3]),
              tone: SeriesChartTone.primary,
            ),
          ],
          highlights: <SeriesChartHighlight>[SeriesChartHighlight(_min(2), 3)],
        ),
      );
      final dot = canvas.circles.single;
      expect(dot.$1.dx, closeTo(240, 0.01));
      expect(dot.$1.dy, closeTo(_top, 0.01));
      expect(dot.$2, SeriesChart.highlightRadius);
      expect(_same(dot.$3.color, _tone(SeriesChartTone.error)), isTrue);
    });
  });

  group('SeriesChart scales', () {
    test('a right-axis line gets its own scale', () {
      final scale = _scale(<SeriesChartLine>[
        SeriesChartLine(
          points: _points(<double?>[2, 3]),
          tone: SeriesChartTone.primary,
        ),
        SeriesChartLine(
          points: _points(<double?>[1000, 1200]),
          tone: SeriesChartTone.secondary,
          axis: ChartValueAxis.right,
        ),
      ]);
      expect(scale.valueRange(ChartValueAxis.left), (2.0, 3.0));
      expect(scale.valueRange(ChartValueAxis.right), (1000.0, 1200.0));
      // Both lines run bottom-left to top-right, each on its own scale.
      for (final (axis, lo, hi) in <(ChartValueAxis, double, double)>[
        (ChartValueAxis.left, 2, 3),
        (ChartValueAxis.right, 1000, 1200),
      ]) {
        expect(scale.yOf(lo, axis, 70), closeTo(_bottom, 0.01));
        expect(scale.yOf(hi, axis, 70), closeTo(_top, 0.01));
      }
    });

    test('a fixed range wins over the data', () {
      final scale = _scale(<SeriesChartLine>[
        SeriesChartLine(
          points: _points(<double?>[0, 0.5]),
          tone: SeriesChartTone.tertiary,
          minY: -1,
          maxY: 1,
        ),
      ]);
      expect(scale.valueRange(ChartValueAxis.left), (-1.0, 1.0));
      expect(scale.yOf(0, ChartValueAxis.left, 70), closeTo(35, 0.01));
    });

    test('a flat series sits in the middle', () {
      final scale = _scale(<SeriesChartLine>[
        SeriesChartLine(
          points: _points(<double?>[-10, -10, -10]),
          tone: SeriesChartTone.warning,
        ),
      ]);
      expect(scale.yOf(-10, ChartValueAxis.left, 70), closeTo(35, 0.01));
    });

    test('from and to set the time range, and data outside is clipped', () {
      final scale = _scale(
        <SeriesChartLine>[
          SeriesChartLine(
            points: _points(<double?>[1, 2, 3, 4, 5]),
            tone: SeriesChartTone.primary,
          ),
        ],
        from: _min(2),
        to: _min(4),
      );
      expect(scale.xOf(_min(2), 240), 0);
      expect(scale.xOf(_min(4), 240), 240);
      expect(scale.xOf(_min(3), 240), 120);
    });

    test('gaps count toward the time range, highlights do not', () {
      final scale = _scale(
        <SeriesChartLine>[
          SeriesChartLine(
            points: _points(<double?>[1, 2, null]),
            tone: SeriesChartTone.primary,
          ),
        ],
        highlights: <SeriesChartHighlight>[SeriesChartHighlight(_min(9), 1)],
      );
      expect(scale.xOf(_min(2), 240), 240);
    });

    testWidgets('the zero line is drawn at zero on the left axis', (
      tester,
    ) async {
      final canvas = await _paint(
        tester,
        _chart(<SeriesChartLine>[
          SeriesChartLine(
            points: _points(<double?>[-0.5, 1.5]),
            tone: SeriesChartTone.tertiary,
          ),
        ], zeroLineY: 0),
      );
      final line = canvas.lines.single;
      const expected = _top + (1 - 0.5 / 2) * (_bottom - _top);
      expect(line.$1.dy, closeTo(expected, 0.01));
      expect(line.$1.dx, 0);
      expect(line.$2.dx, 240);
      expect(_same(line.$3.color, _colors.borderHighlight), isTrue);
    });

    testWidgets('a stepped line holds, then jumps', (tester) async {
      final canvas = await _paint(
        tester,
        _chart(<SeriesChartLine>[
          SeriesChartLine(
            points: _points(<double?>[1, 2]),
            tone: SeriesChartTone.primary,
            stepped: true,
          ),
        ]),
      );
      final metric = _pathsIn(
        canvas,
        SeriesChartTone.primary,
      ).single.$1.computeMetrics().single;
      expect(metric.length, closeTo(240 + (_bottom - _top), 0.01));
      final corner = metric.getTangentForOffset(240)!.position;
      expect(corner.dx, closeTo(240, 0.01));
      expect(corner.dy, closeTo(_bottom, 0.01));
    });

    testWidgets('a dashed line is drawn in pieces', (tester) async {
      final canvas = await _paint(
        tester,
        _chart(<SeriesChartLine>[
          SeriesChartLine(
            points: _points(<double?>[1, 1, 1]),
            tone: SeriesChartTone.warning,
            dashed: true,
          ),
        ]),
      );
      expect(_pathsIn(canvas, SeriesChartTone.warning).length, greaterThan(10));
    });
  });

  group('SeriesChart repaint', () {
    List<SeriesChartLine> lines(double last) => <SeriesChartLine>[
      SeriesChartLine(
        points: _points(<double?>[1, 2, last]),
        tone: SeriesChartTone.primary,
      ),
    ];

    testWidgets('equal data does not repaint; changed data or palette does', (
      tester,
    ) async {
      final a = await _painterOf(tester, _chart(lines(3)));
      Future<bool> repaints(SeriesChart chart, {ThemeData? theme}) async =>
          (await _painterOf(tester, chart, theme: theme)).shouldRepaint(a);
      expect(await repaints(_chart(lines(3))), isFalse);
      expect(await repaints(_chart(lines(4))), isTrue);
      expect(
        await repaints(_chart(lines(3)), theme: SkotiqTheme.light),
        isTrue,
      );
      expect(
        await repaints(
          _chart(
            lines(3),
            markers: <SeriesChartMarker>[SeriesChartMarker(_min(1))],
          ),
        ),
        isTrue,
      );
      expect(await repaints(_chart(lines(3), zeroLineY: 0)), isTrue);
    });
  });

  group('SeriesChart widget', () {
    final chart = SeriesChart(
      lines: <SeriesChartLine>[
        SeriesChartLine(
          points: _points(<double?>[2.1, null, 2.2, 2.0]),
          tone: SeriesChartTone.primary,
        ),
      ],
      markers: <SeriesChartMarker>[SeriesChartMarker(_min(1))],
      semanticLabel: 'HFR across the session, steady near 2.1',
    );

    testWidgets('lays out at 240 x 70 and reads as its sentence', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(chart));

      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(SeriesChart)), _size);
      expect(
        find.bySemanticsLabel('HFR across the session, steady near 2.1'),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('the painter sits inside its own RepaintBoundary', (
      tester,
    ) async {
      await tester.pumpWidget(_host(chart));
      final paint = find.descendant(
        of: find.byType(SeriesChart),
        matching: find.byType(CustomPaint),
      );
      final boundary = find.descendant(
        of: find.byType(SeriesChart),
        matching: find.byType(RepaintBoundary),
      );
      expect(boundary, findsOneWidget);
      expect(find.descendant(of: boundary, matching: paint), findsOneWidget);
    });

    testWidgets('paints in the active theme', (tester) async {
      final canvas = await _paint(tester, chart, theme: SkotiqTheme.redNight);
      expect(
        canvas.paths.any(
          (p) => _same(
            p.$2.color,
            _tone(SeriesChartTone.primary, SkotiqColors.redNight),
          ),
        ),
        isTrue,
      );
    });

    test('more than three lines is refused', () {
      final line = SeriesChartLine(
        points: _points(<double?>[1]),
        tone: SeriesChartTone.primary,
      );
      expect(
        () => SeriesChart(
          lines: <SeriesChartLine>[line, line, line, line],
          semanticLabel: 'x',
        ),
        throwsAssertionError,
      );
    });
  });
}
