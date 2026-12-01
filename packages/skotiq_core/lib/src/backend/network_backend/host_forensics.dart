part of '../network_backend.dart';

/// The linked imaging host's records of why its grader rejected frames.
class HostForensics extends _HostDomain implements FrameForensicsReads {
  HostForensics(super.link);
  @override
  Future<FrameForensicsRecord?> loadForCapturedImage(
    int capturedImageId,
  ) async {
    final response = await _get(
      ForensicsApi.forCapturedImage,
      path: {'imageId': capturedImageId},
    );
    final record = response['record'];
    if (record == null) return null;
    if (record is! Map<String, dynamic>) {
      throw const FormatException(
        'GET /api/forensics/captured-images returned a record that is not '
        'an object',
      );
    }
    return frameForensicsRecordFromWire(record);
  }

  @override
  Future<List<FrameForensicsRecord>> loadRecentForSession(
    String sessionId, {
    int limit = 50,
  }) async {
    final response = await _get(
      ForensicsApi.forSession,
      path: {'sessionId': sessionId},
      query: {'limit': limit},
    );
    return _rowsFromJson(response['records'], frameForensicsRecordFromWire);
  }
}
