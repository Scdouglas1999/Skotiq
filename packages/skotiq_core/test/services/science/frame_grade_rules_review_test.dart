import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show ApiReviewLimits, ApiReviewedFrame;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/database/database.dart'
    as drift
    show DbCapturedImage;

import '../../harness/frame_review_stand_ins.dart';

drift.DbCapturedImage _light({
  required int id,
  double? hfr,
  int? starCount,
  double? guidingRmsTotal,
}) {
  final ts = DateTime(2026, 1, 1);
  return drift.DbCapturedImage(
    id: id,
    filePath: '/tmp/$id.fits',
    fileName: '$id.fits',
    fileFormat: 'fits',
    frameType: 'light',
    exposureDuration: 60,
    binX: 1,
    binY: 1,
    isPlateSolved: true,
    capturedAt: ts,
    createdAt: ts,
    isAccepted: true,
    hfr: hfr,
    starCount: starCount,
    guidingRmsTotal: guidingRmsTotal,
  );
}

double? _d(Object? v) => (v as num?)?.toDouble();

/// The fixture case's limits as the rules the grader dialog holds.
FrameGradeRules _rules(Map<String, Object?> limits) => FrameGradeRules(
  maxHfr: _d(limits['maxHfr']),
  maxFwhm: _d(limits['maxFwhm']),
  maxEccentricity: _d(limits['maxEccentricity']),
  minStars: limits['minStars'] as int?,
  maxGuidingRmsTotalArcsec: _d(limits['maxGuidingRmsTotal']),
);

ApiReviewLimits _limits(FrameGradeRules r) => ApiReviewLimits(
  maxHfr: r.maxHfr,
  maxFwhm: r.maxFwhm,
  maxEccentricity: r.maxEccentricity,
  minStars: r.minStars,
  maxGuidingRmsTotal: r.maxGuidingRmsTotalArcsec,
);

ApiReviewedFrame _frame(Map<String, Object?> f) => ApiReviewedFrame(
  hfr: _d(f['hfr']),
  fwhm: _d(f['fwhm']),
  eccentricity: _d(f['eccentricity']),
  starCount: f['starCount'] as int?,
  guidingRmsTotal: _d(f['guidingRmsTotal']),
);

void main() {
  group('FrameGradeRules.review', () {
    test('every pinned case: the row, its PSF medians and the rules reach '
        'the grader, and its reason comes back on the frame', () async {
      final review = PinnedFrameReview();
      var id = 0;
      for (final c in pinnedReviewCases) {
        final rules = _rules(c.limits);
        if (rules.isEmpty) continue;
        final frame = _light(
          id: ++id,
          hfr: _d(c.frame['hfr']),
          starCount: c.frame['starCount'] as int?,
          guidingRmsTotal: _d(c.frame['guidingRmsTotal']),
        );
        final reviewed = await rules.review(
          review,
          [frame],
          psfMetrics: {
            id: (
              fwhm: _d(c.frame['fwhm']),
              eccentricity: _d(c.frame['eccentricity']),
            ),
          },
        );
        expect(reviewed, {if (c.reason != null) id: c.reason}, reason: '$c');
      }
      expect(review.calls, isNotEmpty);
    });

    test('rejections are keyed by the frame they belong to', () async {
      const rules = FrameGradeRules(maxHfr: 2.5);
      final frames = [
        _light(id: 41, hfr: 3.2, starCount: 30),
        _light(id: 7, hfr: 1.8, starCount: 30),
        _light(id: 19, hfr: 2.6, starCount: 30),
      ];
      final reviewed = await rules.review(
        StandInFrameReview(
          (limits, frame) =>
              frame.hfr! > limits.maxHfr! ? 'HFR ${frame.hfr}' : null,
        ),
        frames,
      );
      expect(reviewed, {41: 'HFR 3.2', 19: 'HFR 2.6'});
    });

    test('no rules, or no frames, asks the grader nothing', () async {
      final review = PinnedFrameReview();
      expect(
        await const FrameGradeRules().review(review, [
          _light(id: 1, starCount: 0),
        ]),
        isEmpty,
      );
      expect(
        await const FrameGradeRules(maxHfr: 2).review(review, []),
        isEmpty,
      );
      expect(review.calls, isEmpty);
    });

    test('a metric that is not a finite number is sent as missing', () async {
      final review = PinnedFrameReview();
      await const FrameGradeRules(maxHfr: 2.5).review(
        review,
        [_light(id: 3, hfr: double.nan, guidingRmsTotal: double.infinity)],
        psfMetrics: {3: (fwhm: double.infinity, eccentricity: null)},
      );
      final sent = review.calls.single.frames[3]!;
      expect(sent.hfr, isNull);
      expect(sent.guidingRmsTotal, isNull);
      expect(sent.fwhm, isNull);
    });

    test('hasActiveRules reflects whether any threshold is set', () {
      expect(const FrameGradeRules().hasActiveRules, isFalse);
      expect(const FrameGradeRules(maxHfr: 3.0).hasActiveRules, isTrue);
    });
  });

  group('FrameReviewWire', () {
    test('a request reads back as it was sent', () {
      for (final c in pinnedReviewCases) {
        final limits = _rules(c.limits);
        final request = FrameReviewWire.request(
          limits: _limits(limits),
          frames: {5: _frame(c.frame)},
        );
        final read = FrameReviewWire.readRequest(
          jsonDecode(jsonEncode(request)) as Map<String, dynamic>,
        );
        expect(read.limits, _limits(limits));
        expect(read.frames, {5: _frame(c.frame)});
      }
    });

    test('a response reads back by frame id', () {
      final response = FrameReviewWire.response({9: 'a', 2: 'b'});
      expect(
        FrameReviewWire.readResponse(
          jsonDecode(jsonEncode(response)) as Map<String, dynamic>,
        ),
        {9: 'a', 2: 'b'},
      );
    });

    test('a frame listed twice, or a fractional star count, is refused', () {
      expect(
        () => FrameReviewWire.readRequest({
          'limits': <String, dynamic>{},
          'frames': [
            {'id': 1},
            {'id': 1},
          ],
        }),
        throwsFormatException,
      );
      expect(
        () => FrameReviewWire.readRequest({
          'limits': {'minStars': 2.5},
          'frames': <Object>[],
        }),
        throwsFormatException,
      );
    });
  });
}
