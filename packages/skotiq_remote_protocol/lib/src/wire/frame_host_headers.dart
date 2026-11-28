/// Headers on the host's last-image JPEG that name the frame by the host's
/// own record of it: the scratch file that holds the capture served and the
/// instant the host saved it under. A client shows the frame by these, so a
/// region marked on it names a frame the host knows.
const String kFrameHostPathHeader = 'x-frame-host-path';
const String kFrameHostAtHeader = 'x-frame-host-at';

/// The headers for [frame]: the path percent-encoded, as a header carries
/// only ASCII, and the instant in UTC epoch milliseconds.
Map<String, String> frameHostHeaders(
  ({String path, DateTime capturedAt}) frame,
) => <String, String>{
  kFrameHostPathHeader: Uri.encodeComponent(frame.path),
  kFrameHostAtHeader: '${frame.capturedAt.toUtc().millisecondsSinceEpoch}',
};

/// The frame the headers name, or null unless both are present and read.
({String path, DateTime capturedAt})? frameHostFromHeaders({
  required String? path,
  required String? at,
}) {
  if (path == null || at == null) return null;
  final int? millis = int.tryParse(at);
  if (millis == null) return null;
  final String decoded;
  try {
    decoded = Uri.decodeComponent(path);
  } on ArgumentError {
    return null;
  }
  if (decoded.isEmpty) return null;
  return (
    path: decoded,
    capturedAt: DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true),
  );
}
