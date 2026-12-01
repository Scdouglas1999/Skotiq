import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire_models.dart';

void main() {
  test('a stored row reads back what the host wrote', () {
    final json = const StoredRow('created', 42).toJson();
    expect(json, {'status': 'created', 'id': 42});
    final read = StoredRow.fromJson(json);
    expect((read.status, read.id), ('created', 42));
  });

  test('a stored row without a positive whole id is refused', () {
    for (final id in [null, 0, -3, 1.5, '42']) {
      expect(
        () => StoredRow.fromJson({'status': 'saved', 'id': id}),
        throwsFormatException,
        reason: '$id',
      );
    }
    expect(() => StoredRow.fromJson({'id': 4}), throwsFormatException);
  });

  test('a saved profile reads back the id the host wrote', () {
    final json = const ProfileSaved(42).toJson();
    expect(jsonEncode(json), '{"status":"saved","id":"42"}');
    expect(ProfileSaved.fromJson(json).id, 42);
    expect(ProfileSaved.fromJson({'id': 7}).id, 7);
  });

  test('a saved profile without a positive id is refused', () {
    for (final id in [null, '0', '-3', 'abc', '']) {
      expect(
        () => ProfileSaved.fromJson({'status': 'saved', 'id': id}),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'Profile save response did not contain a valid positive id',
          ),
        ),
        reason: '$id',
      );
    }
  });
}
