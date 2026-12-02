// The shared viewing session's times go out as UTC instants with a `Z`.
import 'package:skotiq_remote_protocol/src/wire/collaboration_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('viewer, chat and annotation times carry their offset', () {
    final local = DateTime(2026, 12, 2, 21, 30);
    final wire = local.toUtc().toIso8601String();
    expect(
      CollaborationViewer(
        viewerId: 'v',
        name: 'n',
        joinedAt: local,
      ).toJson()['joinedAt'],
      wire,
    );
    expect(
      CollaborationChatMessage(
        viewerId: 'v',
        viewerName: 'n',
        message: 'm',
        timestamp: local,
      ).toJson()['timestamp'],
      wire,
    );
    expect(
      CollaborationAnnotation(
        annotationId: 'a',
        viewerId: 'v',
        kind: 'k',
        payload: const {},
        timestamp: local,
      ).toJson()['timestamp'],
      wire,
    );
  });
}
