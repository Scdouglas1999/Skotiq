// The tracked-star list the built-in multi-star guider reports rides in the
// guider status a host serves (`GET /api/guider/status`). A break here empties
// the guider UI's star list on a linked client.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

const _lockStar = GuideStar(
  id: 2,
  x: 123.5,
  y: 64.25,
  flux: 5000.0,
  snr: 18.4,
  isLock: true,
  residual: 0.42,
  weight: 0.7,
);

void main() {
  group('GuideStar.fromJson', () {
    test('reads the star the host wrote, lock and residual included', () {
      final star = GuideStar.fromJson(
        jsonDecode(jsonEncode(_lockStar.toJson())) as Map<String, dynamic>,
      );
      expect(star, equals(_lockStar));
    });

    test('an unmatched star keeps a null residual', () {
      const unmatched = GuideStar(id: 1, x: 10.0, y: 11.0);
      final star = GuideStar.fromJson(unmatched.toJson());
      expect(star.residual, isNull);
      expect(star, equals(unmatched));
    });

    test('a star in another spelling is refused', () {
      final camel = _lockStar.toJson()
        ..remove('is_lock')
        ..['isLock'] = true;
      final partial = {'id': 0, 'x': 1.0, 'y': 2.0, 'is_lock': false};
      for (final row in [camel, partial]) {
        expect(() => GuideStar.fromJson(row), throwsFormatException);
      }
    });
  });

  group('Phd2Status.trackedStars', () {
    test(
      'defaults to empty (PHD2 / external guiders report no per-star list)',
      () {
        const status = Phd2Status(state: 'Guiding', connected: true);
        expect(status.trackedStars, isEmpty);
      },
    );

    test('the status body carries the tracked stars both ways', () {
      const status = Phd2Status(
        state: 'Guiding',
        connected: true,
        rmsRa: 0.4,
        rmsDec: 0.3,
        rmsTotal: 0.5,
        trackedStars: [_lockStar, GuideStar(id: 1, x: 60.0, y: 64.0, snr: 9.0)],
      );
      final json = status.toJson();
      expect(((json['trackedStars'] as List).first as Map)['is_lock'], isTrue);

      final decoded = Phd2Status.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );
      expect(decoded.trackedStars, status.trackedStars);
      expect(decoded.rmsTotal, 0.5);
    });

    test('a status without a star list reads as none', () {
      final json = const Phd2Status(state: 'Guiding', connected: true).toJson()
        ..remove('trackedStars');
      expect(Phd2Status.fromJson(json).trackedStars, isEmpty);
    });

    test('a malformed star list is refused', () {
      final json = const Phd2Status(state: 'Guiding', connected: true).toJson();
      for (final stars in [
        'not a list',
        [42],
      ]) {
        expect(
          () => Phd2Status.fromJson({...json, 'trackedStars': stars}),
          throwsFormatException,
        );
      }
    });
  });
}
