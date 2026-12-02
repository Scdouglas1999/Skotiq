part of '../network_backend.dart';

/// One linked-only area of the imaging host (`host_*.dart`), served over the
/// link of a [NetworkBackend]. [RemoteHost] builds one of each per backend.
///
/// The request helpers below are the link's, so a domain's requests are sent
/// exactly as the link sends its own.
abstract class _HostDomain {
  _HostDomain(this._link);

  final NetworkBackend _link;

  Future<Map<String, dynamic>> _get(
    ApiEndpoint endpoint, {
    Map<String, Object> path = const {},
    Map<String, dynamic>? query,
  }) => _link._get(endpoint, path: path, query: query);

  Future<Map<String, dynamic>> _post(
    ApiEndpoint endpoint, {
    Map<String, Object> path = const {},
    Map<String, dynamic>? body,
    Map<String, String>? headers,
    int maxAttempts = 3,
    Duration? timeout,
  }) => _link._post(
    endpoint,
    path: path,
    body: body,
    headers: headers,
    maxAttempts: maxAttempts,
    timeout: timeout,
  );

  Future<Map<String, dynamic>> _put(
    ApiEndpoint endpoint, {
    Map<String, Object> path = const {},
    Map<String, dynamic>? body,
  }) => _link._put(endpoint, path: path, body: body);

  Future<void> _delete(
    ApiEndpoint endpoint, {
    Map<String, Object> path = const {},
    Map<String, dynamic>? query,
  }) => _link._delete(endpoint, path: path, query: query);

  Future<Uint8List> _downloadBytes(
    ApiEndpoint endpoint, {
    Map<String, Object> path = const {},
    Map<String, dynamic>? query,
  }) => _link._downloadBytes(endpoint, path: path, query: query);

  Future<({Uint8List bytes, Map<String, String> headers})>
  _downloadBytesWithHeaders(
    ApiEndpoint endpoint, {
    Map<String, Object> path = const {},
    Map<String, dynamic>? query,
  }) => _link._downloadBytesWithHeaders(endpoint, path: path, query: query);

  Future<void> _downloadToFile(
    ApiEndpoint endpoint,
    String localPath, {
    Map<String, Object> path = const {},
    void Function(double)? onProgress,
  }) => _link._downloadToFile(
    endpoint,
    localPath,
    path: path,
    onProgress: onProgress,
  );

  Future<Map<String, dynamic>> _postRaw(
    ApiEndpoint endpoint, {
    required Map<String, dynamic> query,
    required Uint8List bytes,
    String contentType = 'application/octet-stream',
    Duration? timeout,
    int maxAttempts = 3,
  }) => _link._postRaw(
    endpoint,
    query: query,
    bytes: bytes,
    contentType: contentType,
    timeout: timeout,
    maxAttempts: maxAttempts,
  );

  Future<Uint8List> _postRawBytes(
    ApiEndpoint endpoint, {
    Map<String, Object> path = const {},
    required Map<String, dynamic> body,
  }) => _link._postRawBytes(endpoint, path: path, body: body);

  List<T> _rowsFromJson<T>(
    Object? source,
    T Function(Map<String, dynamic>) decoder,
  ) => _link._rowsFromJson(source, decoder);

  String? _headerValue(Map<String, String> headers, String name) =>
      _link._headerValue(headers, name);

  List<Map<String, dynamic>> _domainObjectRows(
    Map<String, dynamic> response,
    String field,
    String request,
  ) => _link._domainObjectRows(response, field, request);

  Map<String, dynamic>? _domainNullableObject(
    Map<String, dynamic> response,
    String field,
    String request,
  ) => _link._domainNullableObject(response, field, request);

  int _domainId(Map<String, dynamic> response, String request) =>
      _link._domainId(response, request);

  List<Map<String, dynamic>> _sessionScienceObjectList(
    Map<String, dynamic> response,
    String field,
    String request,
  ) => _link._sessionScienceObjectList(response, field, request);

  List<T> _sessionScienceRows<T>(
    Map<String, dynamic> response,
    String field,
    String endpoint,
    T Function(Map<String, dynamic> json, String endpoint, int index) read,
    int Function(T row) idOf,
  ) => _link._sessionScienceRows(response, field, endpoint, read, idOf);

  Map<String, dynamic> _sessionScienceObject(
    Map<String, dynamic> response,
    String field,
    String request,
  ) => _link._sessionScienceObject(response, field, request);

  Map<String, dynamic>? _sessionScienceNullableObject(
    Map<String, dynamic> response,
    String field,
    String request,
  ) => _link._sessionScienceNullableObject(response, field, request);

  num _sessionScienceNumber(
    Map<String, dynamic> response,
    String field,
    String request,
  ) => _link._sessionScienceNumber(response, field, request);

  List<Map<String, dynamic>> _narratorEventsList(Map<String, dynamic> json) =>
      _link._narratorEventsList(json);

  PsfFieldTileRow _psfFieldTileFromJson(
    Map<String, dynamic> json,
    String endpoint,
    int rowIndex,
  ) => _link._psfFieldTileFromJson(json, endpoint, rowIndex);

  void _validateReplayRunId(int runId) => _link._validateReplayRunId(runId);

  void _validateReplayPageRequest({required int limit, required int offset}) =>
      _link._validateReplayPageRequest(limit: limit, offset: offset);

  Map<String, dynamic> _requireStackingObject(
    Map<String, dynamic> json,
    String key,
    String endpoint,
  ) => _link._requireStackingObject(json, key, endpoint);

  LiveStackingStats _requireStackingStats(
    Map<String, dynamic> json,
    String endpoint,
  ) => _link._requireStackingStats(json, endpoint);

  int _requireStackingChannels(Map<String, dynamic> json, String endpoint) =>
      _link._requireStackingChannels(json, endpoint);

  RemoteStackedResult _savedStackResultFromJson(
    Map<String, dynamic> json,
    String endpoint,
  ) => _link._savedStackResultFromJson(json, endpoint);

  Uint16List _decodeStackingPreview(
    Uint8List bytes,
    int width,
    int height,
    int channels,
    String endpoint,
  ) => _link._decodeStackingPreview(bytes, width, height, channels, endpoint);

  JournalNote _journalNoteFromMutationResponse(Map<String, dynamic> response) =>
      _link._journalNoteFromMutationResponse(response);

  DefectMapStatus _defectMapStatusFromJson(Map<String, dynamic> status) =>
      _link._defectMapStatusFromJson(status);

  /// POST a post-session op, await its job, and return the result envelope.
  ///
  /// Throws an [IoException] when the job ends `failed` / `cancelled` (the
  /// host's structured error, if any, is folded into the message), or a
  /// [ValidationException] when the terminal job carries no result map (a
  /// server contract violation).
  Future<Map<String, dynamic>> _runPostSessionJob(
    ApiEndpoint endpoint,
    Map<String, dynamic> args, {
    Map<String, Object> path = const {},
    required Duration timeout,
  }) async {
    final start = await _post(endpoint, path: path, body: args);
    final jobId = start['jobId'] as String?;
    if (jobId == null || jobId.isEmpty) {
      throw ValidationException(
        message: '${endpoint.route.signature} did not return a jobId',
        userMessage: 'The host did not accept the operation.',
      );
    }
    final job = await _link.awaitJobCompletion(jobId, timeout: timeout);
    if (job.state != 'succeeded') {
      final detail = job.error?['message'] ?? job.error?['code'] ?? job.state;
      throw IoException(
        message:
            '${endpoint.route.signature} job ${job.jobId} ended ${job.state}: '
            '$detail',
        userMessage: 'The operation failed on the host.',
      );
    }
    final result = job.result;
    if (result == null) {
      throw ValidationException(
        message:
            '${endpoint.route.signature} job ${job.jobId} succeeded with no result',
        userMessage: 'The host returned an empty result.',
      );
    }
    return result;
  }
}
