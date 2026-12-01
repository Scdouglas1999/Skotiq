import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show ApiReviewLimits, ApiReviewedFrame;
import 'package:skotiq_core/backend.dart' show FrameReviewWire;
import 'package:skotiq_core/providers.dart' show frameReviewProvider;
import 'package:skotiq_desktop/headless_api/handlers/science_handlers.dart';
import 'package:shelf/shelf.dart';

import '../../../../packages/skotiq_core/test/harness/frame_review_stand_ins.dart';
import 'handler_test_helpers.dart';

/// `POST /api/science/frame-review`: a phone's Image Grader preview, answered
/// by this host's grader.
void main() {
  late ProviderContainer container;
  late ScienceHandlers handlers;

  setUp(() {
    container = ProviderContainer(
      overrides: [frameReviewProvider.overrideWithValue(PinnedFrameReview())],
    );
    handlers = ScienceHandlers(container);
  });

  tearDown(() => container.dispose());

  Future<Response> post(Object? body) => translateHandlerErrors(
    handlers.handleReviewFrames(
      Request(
        'POST',
        Uri.parse('http://localhost/api/science/frame-review'),
        body: jsonEncode(body),
      ),
    ),
  );

  test('each frame comes back with the reason the grader gives it', () async {
    final response = await post(
      FrameReviewWire.request(
        limits: const ApiReviewLimits(maxHfr: 2),
        frames: const {
          12: ApiReviewedFrame(hfr: 3.5),
          4: ApiReviewedFrame(
            hfr: 1.8,
            fwhm: 2.5,
            eccentricity: 0.3,
            starCount: 220,
            guidingRmsTotal: 0.4,
          ),
        },
      ),
    );

    expect(response.statusCode, HttpStatus.ok);
    final rejections = FrameReviewWire.readResponse(
      jsonDecode(await response.readAsString()) as Map<String, dynamic>,
    );
    expect(rejections, {
      12: pinnedReviewReason({'maxHfr': 2}, {'hfr': 3.5}),
    });
    expect(rejections[12], 'Auto-grade: HFR 3.50 > 2.00');
  });

  test('a body that is not a review is a bad request', () async {
    final response = await post({
      'limits': {'maxHfr': 'two'},
      'frames': <Object>[],
    });
    expect(response.statusCode, HttpStatus.badRequest);
  });
}
