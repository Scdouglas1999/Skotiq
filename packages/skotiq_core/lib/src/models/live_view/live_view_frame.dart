// A live-view frame as a client shows it: the JPEG bytes of one binary frame
// and the [LiveViewFrameMeta] text frame that announced it.

import 'dart:typed_data';

import 'package:skotiq_remote_protocol/wire.dart' show LiveViewFrameMeta;

/// A single live-view JPEG frame plus its sidecar metadata.
class LiveViewFrame {
  /// JPEG-encoded frame bytes. Suitable to pass directly to
  /// `Image.memory(jpeg)` or `ui.decodeImageFromList(jpeg)`.
  final Uint8List jpeg;

  /// Device id the frame was captured from. Mirrors the `deviceId` the
  /// client passed in its `subscribe` message so a single socket
  /// multiplexing several cameras can route frames to the correct
  /// viewer.
  final String deviceId;

  /// Width of the encoded JPEG in pixels.
  final int width;

  /// Height of the encoded JPEG in pixels.
  final int height;

  /// Monotonically increasing frame counter assigned by the server.
  /// Starts at 1 on the first frame sent to a given subscriber, resets
  /// on resubscribe. Lets the client detect dropped frames (gap > 1) or
  /// out-of-order delivery (rare on WS, but possible on flaky links).
  final int frameNumber;

  /// UTC wall-clock time the server encoded the frame. Use only as a
  /// display hint; not monotonic and subject to NTP slew.
  final DateTime serverTimestamp;

  const LiveViewFrame({
    required this.jpeg,
    required this.deviceId,
    required this.width,
    required this.height,
    required this.frameNumber,
    required this.serverTimestamp,
  });

  /// The frame [meta] announced, holding the binary frame that followed it.
  factory LiveViewFrame.fromMeta(LiveViewFrameMeta meta, Uint8List jpeg) =>
      LiveViewFrame(
        jpeg: jpeg,
        deviceId: meta.deviceId,
        width: meta.width,
        height: meta.height,
        frameNumber: meta.frameNumber,
        serverTimestamp: meta.serverTimestamp,
      );
}
