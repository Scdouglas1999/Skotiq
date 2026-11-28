/// The imaging host's record of its scratch frames: the instant each scratch
/// file's frame was saved under, and which camera capture it is.
///
/// The live view writes every frame over one file per camera, so a path alone
/// does not say which frame it holds. The camera's timestamp for a capture
/// is the key the last-image endpoint can look a frame up by; the instant is
/// what a client shows the frame by and names it by.
class ScratchFrameLedger {
  final Map<String, DateTime> _frameAt = <String, DateTime>{};

  /// The camera timestamp of the capture each camera last handed over.
  final Map<String, String> _lastCapture = <String, String>{};

  /// The capture each camera's scratch file was saved from.
  final Map<String, ({String capture, String path})> _savedCapture =
      <String, ({String capture, String path})>{};

  /// [deviceId] handed over the capture stamped [cameraTimestamp].
  void noteCapture(String deviceId, String cameraTimestamp) {
    _lastCapture[deviceId] = cameraTimestamp;
  }

  /// A write to [path] began. Until it is [saved], neither it nor the same
  /// name under another extension holds a frame anyone can name.
  void beginWrite(String path) {
    final String stem = _withoutExtension(path);
    _frameAt.removeWhere((key, _) => _withoutExtension(key) == stem);
    _savedCapture.removeWhere(
      (_, saved) => _withoutExtension(saved.path) == stem,
    );
  }

  /// [deviceId]'s last capture was saved at [path] under [capturedAt].
  void saved(String deviceId, String path, DateTime capturedAt) {
    _frameAt[path] = capturedAt;
    final String? capture = _lastCapture[deviceId];
    if (capture != null) {
      _savedCapture[deviceId] = (capture: capture, path: path);
    }
  }

  /// The instant the frame [path] holds was saved under.
  DateTime? frameAt(String path) => _frameAt[path];

  /// The scratch file holding [deviceId]'s capture [cameraTimestamp], and
  /// its instant; null unless that capture is what the file holds now.
  ({String path, DateTime capturedAt})? frameOfCapture(
    String deviceId,
    String cameraTimestamp,
  ) {
    final saved = _savedCapture[deviceId];
    if (saved == null || saved.capture != cameraTimestamp) return null;
    final DateTime? at = _frameAt[saved.path];
    if (at == null) return null;
    return (path: saved.path, capturedAt: at);
  }

  static String _withoutExtension(String path) {
    final int dot = path.lastIndexOf('.');
    final int slash = path.lastIndexOf(RegExp(r'[/\\]'));
    return dot > slash ? path.substring(0, dot) : path;
  }
}
