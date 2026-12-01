// The center charts' scales: value labels on the left (and right for a
// second-axis line), clock labels underneath, legends that fit whole at the
// owner's 744 px center, in the 120 px row and the 96 px compact row, at
// 1.0x and 1.3x text.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/night_control/center/chart_axes.dart';
import 'package:skotiq_app/screens/night_control/center/session_charts_row.dart';
import 'package:skotiq_app/screens/night_control/night_format.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../golden/surface_golden_harness.dart';
import '../fixtures/night_fixtures.dart';
import 'center_test_support.dart';

/// Pumps the row in a 744 px center: [bodyHeight] 758 gives the 120 px row,
/// 700 the 96 px compact one.
Future<void> _pumpRow(
  WidgetTester tester, {
  required bool ready,
  required double bodyHeight,
  required double textScale,
}) async {
  await pumpCenter(
    tester,
    centerOverrides(
      ready ? NightFixtures.ready() : NightFixtures.running(),
      lastAutofocus: const NightAutofocusCurveVm(
        points: <(int, double)>[
          (45200, 3.4),
          (45300, 2.7),
          (45400, 2.1),
          (45500, 2.0),
          (45600, 2.6),
        ],
        bestPosition: 45484,
        bestHfr: 1.98,
        temperature: 13.1,
      ),
    ),
    size: Size(744, bodyHeight),
    textScale: textScale,
    child: const Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: 744, child: SessionChartsRow()),
    ),
  );
  await tester.pump();
}

/// Every text in the row lies inside the row, and no single-line text was
/// cut short except by design (none here).
void _expectEverythingInside(WidgetTester tester, String why) {
  expect(tester.takeException(), isNull, reason: why);
  final row = tester.getRect(find.byType(SessionChartsRow));
  for (final element in find.byType(RichText).evaluate()) {
    final paragraph = element.renderObject! as RenderParagraph;
    final rect = tester.getRect(find.byWidget(element.widget));
    final text = paragraph.text.toPlainText();
    expect(rect.top, greaterThanOrEqualTo(row.top - 0.5),
        reason: '$why: "$text" starts above the row');
    expect(rect.bottom, lessThanOrEqualTo(row.bottom + 0.5),
        reason: '$why: "$text" runs below the row');
    expect(paragraph.didExceedMaxLines, isFalse,
        reason: '$why: "$text" is cut short');
  }
}

String _texts(WidgetTester tester) => tester
    .widgetList<RichText>(find.byType(RichText))
    .map((r) => r.text.toPlainText())
    .join('\n');

void main() {
  setUpAll(SurfaceGoldenHarness.ensureFonts);

  group('ticks', () {
    test('round values inside the range, at most the count asked for', () {
      expect(ChartScale.ticksWithin(1.98, 3.05, 3).values,
          <double>[2.0, 2.5, 3.0]);
      expect(ChartScale.ticksWithin(-0.95, 0.95, 3).values,
          <double>[-0.5, 0, 0.5]);
      expect(ChartScale.ticksWithin(-1.12, 1.12, 3).values, <double>[-1, 0, 1]);
      // Only two fit: the ends stay, the middle goes.
      expect(ChartScale.ticksWithin(-1.12, 1.12, 2).values, <double>[-1, 1]);
      expect(ChartScale.ticksWithin(-10.2, 16, 2).values, <double>[-10, 10]);
    });

    test('decimals follow the step', () {
      expect(ChartScale.decimalsFor(10), 0);
      expect(ChartScale.decimalsFor(0.5), 1);
      expect(ChartScale.decimalsFor(0.25), 2);
    });

    test('clock ticks fit the span and the room', () {
      final from = DateTime(2026, 10, 19, 19, 48);
      final to = DateTime(2026, 10, 19, 23, 52);
      expect(ChartScale.clockTicks(from, to, 4).map((t) => t.hour),
          [20, 21, 22, 23]);
      expect(ChartScale.clockTicks(from, to, 2).map((t) => t.hour), [20, 22]);
      final ten = ChartScale.clockTicks(
        DateTime(2026, 10, 19, 23, 42),
        DateTime(2026, 10, 19, 23, 52),
        5,
      );
      expect(ten.map((t) => t.minute), [44, 46, 48, 50, 52]);
    });
  });

  testWidgets('clock labels are evenly spaced at every width', (tester) async {
    // The planner's altitude well: an hour either side of a 02:57-13:45 dark.
    final from = DateTime(2026, 11, 11, 1, 57);
    final to = DateTime(2026, 11, 11, 14, 45);
    final points = <(DateTime, double?)>[
      for (var m = 0; m <= to.difference(from).inMinutes; m += 30)
        (from.add(Duration(minutes: m)), 45),
    ];
    for (var width = 200.0; width <= 480; width += 10) {
      await tester.pumpWidget(
        MaterialApp(
          theme: SkotiqTheme.dark,
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: 110,
              child: NightChartAxes(
                from: from,
                to: to,
                leftTicks: const <double>[0, 30, 60, 90],
                leftUnit: '°',
                lines: <SeriesChartLine>[
                  SeriesChartLine(
                    points: points,
                    tone: SeriesChartTone.primary,
                    minY: 0,
                    maxY: 90,
                  ),
                ],
                semanticLabel: 'altitude',
              ),
            ),
          ),
        ),
      );
      final hours = <int>[
        for (final text in find
            .textContaining(RegExp(r'^\d\d:00$'))
            .evaluate()
            .map((e) => (e.widget as Text).data!))
          int.parse(text.substring(0, 2)),
      ];
      expect(hours.length, greaterThanOrEqualTo(2), reason: 'at $width px');
      final steps = <int>{
        for (var i = 1; i < hours.length; i++) hours[i] - hours[i - 1],
      };
      expect(steps, hasLength(1), reason: 'at $width px: $hours');
    }
  });

  testWidgets('a nearly flat series gets labels that tell its ticks apart',
      (tester) async {
    // Two frames at 6.0912 and 6.0953 px: two-decimal labels on round steps
    // inside a 0.004 px range all printed "6.09".
    final t0 = DateTime(2026, 11, 26, 10, 24);
    await tester.pumpWidget(
      MaterialApp(
        theme: SkotiqTheme.dark,
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 320,
            height: 110,
            child: NightChartAxes(
              leftUnit: ' px',
              rightGrouped: true,
              lines: <SeriesChartLine>[
                SeriesChartLine(
                  points: <(DateTime, double?)>[
                    (t0, 6.0953),
                    (t0.add(const Duration(minutes: 10)), 6.0912),
                  ],
                  tone: SeriesChartTone.primary,
                ),
                SeriesChartLine(
                  points: <(DateTime, double?)>[
                    (t0, 73),
                    (t0.add(const Duration(minutes: 10)), 72),
                  ],
                  tone: SeriesChartTone.secondary,
                  axis: ChartValueAxis.right,
                ),
              ],
              semanticLabel: 'HFR',
            ),
          ),
        ),
      ),
    );
    final texts = <String>[
      for (final e in find.byType(Text).evaluate()) (e.widget as Text).data!,
    ];
    final left = <String>[
      for (final t in texts)
        if (RegExp(r'^\d+\.\d+( px)?$').hasMatch(t)) t.replaceAll(' px', ''),
    ];
    final right = <String>[
      for (final t in texts)
        if (RegExp(r'^\d+$').hasMatch(t)) t,
    ];
    expect(left.length, greaterThanOrEqualTo(2), reason: '$texts');
    expect(left.toSet(), hasLength(left.length), reason: 'left: $left');
    expect(right.length, greaterThanOrEqualTo(2), reason: '$texts');
    expect(right.toSet(), hasLength(right.length), reason: 'right: $right');
  });

  testWidgets('a nearly flat strip gets labels that tell its ticks apart',
      (tester) async {
    // A cooler holding -10.00 / -9.99 C.
    final t0 = DateTime(2026, 11, 26, 10, 24);
    await tester.pumpWidget(
      MaterialApp(
        theme: SkotiqTheme.dark,
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 320,
            height: 160,
            child: NightChartStrips(
              semanticLabel: 'cooler',
              strips: <NightChartStrip>[
                NightChartStrip(
                  unit: '°C',
                  lines: <SeriesChartLine>[
                    SeriesChartLine(
                      points: <(DateTime, double?)>[
                        (t0, -10.0),
                        (t0.add(const Duration(minutes: 10)), -9.99),
                      ],
                      tone: SeriesChartTone.primary,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final labels = <String>[
      for (final e in find.byType(Text).evaluate())
        if (RegExp(r'^[-\u2212]?\d+(\.\d+)?$')
            .hasMatch((e.widget as Text).data!))
          (e.widget as Text).data!,
    ];
    expect(labels.length, greaterThanOrEqualTo(2), reason: '$labels');
    expect(labels.toSet(), hasLength(labels.length), reason: '$labels');
  });

  for (final (bodyHeight, row) in const <(double, String)>[
    (758, '120 px row'),
    (700, '96 px row'),
  ]) {
    for (final scale in const <double>[1.0, 1.3]) {
      final why = '744 px, $row, ${scale}x';
      testWidgets('during a run: scales and legends fit at $why',
          (tester) async {
        await _pumpRow(
          tester,
          ready: false,
          bodyHeight: bodyHeight,
          textScale: scale,
        );
        _expectEverythingInside(tester, why);
        final text = _texts(tester);
        // A value scale with its unit on each chart.
        expect(text, contains(' px'), reason: 'HFR and guide units');
        expect(text, contains('°C'), reason: 'temperature unit');
        // The focuser position in its own band, with its unit.
        expect(text, contains(nightGrouped(45600)));
        expect(text, contains('steps'));
        // Clock labels under the charts.
        expect(text, contains('22:00'));
        expect(text, contains('23:50'));
        // Every line keeps its key.
        for (final key in <String>[
          'HFR',
          'stars',
          'RA',
          'Dec',
          'focuser',
          'position',
        ]) {
          expect(text, contains(key), reason: '$why: the $key key');
        }
      });
    }
  }

  testWidgets('at 1.0x in the 120 px row the legends keep their numbers',
      (tester) async {
    await _pumpRow(tester, ready: false, bodyHeight: 758, textScale: 1);
    final text = _texts(tester);
    expect(text, contains('RA 0.23 px'));
    expect(text, contains('Dec 0.21 px'));
    expect(text, contains('rejected'));
    expect(text, contains('HFR 2.13'));
  });

  for (final scale in const <double>[1.0, 1.3]) {
    testWidgets('before a run the focus curve has its scales at ${scale}x',
        (tester) async {
      await _pumpRow(tester, ready: true, bodyHeight: 700, textScale: scale);
      _expectEverythingInside(tester, 'ready, 96 px row, ${scale}x');
      final chart = tester.widget<SkotiqChart>(find.byType(SkotiqChart));
      final y = chart.y;
      // HFR 2.0 to 3.4, padded by 15 % of the span each way.
      expect(
        <String>[for (final v in y.ticks!) y.format!(v)],
        <String>['1.8', '3.6'],
      );
      expect(
        <String>[for (final v in chart.x.ticks!) chart.x.format!(v)],
        <String>[nightGrouped(45200), nightGrouped(45600)],
      );
    });
  }
}
