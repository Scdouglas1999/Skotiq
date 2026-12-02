import 'dart:typed_data';

import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;

/// A linear, unstretched FITS read: the raw sensor pixels plus dimensions.
///
/// Mirrors the subset of [bridge.FitsLinearReadResult] the Stack-and-Share
/// orchestrator consumes, so the [StackingEngineSeam] exposes a plain value
/// type rather than leaking the generated bridge class through the seam (which
/// keeps the seam trivially fakeable in tests).
class LinearFrameData {
  /// Frame width in pixels.
  final int width;

  /// Frame height in pixels.
  final int height;

  /// Linear (unstretched) sensor samples, `width * height` long. BZERO/BSCALE
  /// have already been applied by the FITS reader.
  final List<double> linearData;

  /// The Bayer pattern declared by the frame's FITS `BAYERPAT` geometry
  /// (`"RGGB"`/`"BGGR"`/`"GRBG"`/`"GBRG"`), or `null` when the frame carries no
  /// CFA geometry (i.e. a monochrome frame, or a frame already debayered).
  ///
  /// This is the canonical per-frame OSC signal the orchestrator branches on:
  /// a non-null pattern means the linear samples are a raw Bayer mosaic that
  /// must be debayered before (or instead of) being treated as luminance. The
  /// orchestrator never infers color from anything else — there is no silent
  /// "assume RGGB" fallback, because debayering with the wrong pattern would
  /// scramble the color mosaic without surfacing an error.
  final String? bayerPattern;

  const LinearFrameData({
    required this.width,
    required this.height,
    required this.linearData,
    this.bayerPattern,
  });
}

/// The native calls a Stack & Share build makes outside its build request:
/// the linear frame read and the auto-stretch. [BridgeStackingEngineSeam]
/// forwards them to the bridge; tests substitute a fake so the orchestrator
/// runs without native code.
abstract class StackingEngineSeam {
  /// Read a frame's unstretched linear pixels (science read path) so the
  /// integration works on genuine sensor values rather than display bytes.
  ///
  /// The returned [LinearFrameData.bayerPattern] carries the frame's CFA
  /// geometry (or `null` for mono), which the orchestrator uses to decide
  /// whether the samples must be debayered for an OSC stack.
  Future<LinearFrameData> readLinearFrame(String filePath);

  /// Auto-stretch an integrated buffer into an 8-bit RGBA display buffer via a
  /// MAD-based PixInsight Screen-Transfer-Function (STF) stretch.
  ///
  /// [channels] selects the layout of [data]:
  ///
  /// - `1` (default) — `data` is a single luminance plane (`width * height`
  ///   u16 samples). Forwarded to the native grayscale STF
  ///   (`apiAutoStretchImage`), which renders the stretched luminance into all
  ///   three RGB bytes of each output pixel.
  /// - `3` — `data` is interleaved RGB16 (`width * height * 3` u16 samples, the
  ///   layout the OSC live stacker emits). Forwarded to the native color STF
  ///   (`apiAutoStretchColorImage`), which stretches each channel independently
  ///   with its own STF (PixInsight's default "Unlinked" mode), maximizing
  ///   per-channel contrast. The STF math lives in one place (Rust
  ///   `imaging/src/stretch.rs`) so the color render matches every other
  ///   native color-capture path bit-for-bit.
  ///
  /// Any other channel count is a hard error: there is no display layout for it
  /// and picking one would render a wrong image.
  Uint8List autoStretch({
    required int width,
    required int height,
    required List<int> data,
    int channels = 1,
  });
}

/// Production [StackingEngineSeam] that forwards to the native bridge.
class BridgeStackingEngineSeam implements StackingEngineSeam {
  const BridgeStackingEngineSeam();

  @override
  Future<LinearFrameData> readLinearFrame(String filePath) async {
    final read = await bridge.apiReadFitsLinearData(filePath: filePath);
    return LinearFrameData(
      width: read.width,
      height: read.height,
      linearData: read.linearData,
      bayerPattern: read.bayerPattern,
    );
  }

  @override
  Uint8List autoStretch({
    required int width,
    required int height,
    required List<int> data,
    int channels = 1,
  }) {
    switch (channels) {
      case 1:
        return bridge.apiAutoStretchImage(
          width: width,
          height: height,
          data: data,
        );
      case 3:
        return bridge.apiAutoStretchColorImage(
          width: width,
          height: height,
          data: data,
        );
      default:
        throw ArgumentError.value(
          channels,
          'channels',
          'auto-stretch supports 1 (luminance) or 3 (interleaved RGB16) '
              'channels only',
        );
    }
  }
}
