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
}
