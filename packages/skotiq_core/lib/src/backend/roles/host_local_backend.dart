import 'dart:typed_data';

import 'package:skotiq_bridge/skotiq_bridge.dart' show FitsReadResult;

import '../../models/imaging/fits_keyword_write.dart';
import 'backend_role.dart';

/// What only the process the rig is wired to can do: read and rewrite the
/// frame files on its disk, stretch pixels it holds in memory, and configure
/// its own sequencer. Offered by the backend of that process, and by the
/// backends with no host behind them, which refuse it; a linked client asks
/// its host's routes for what it needs instead.
abstract interface class HostLocalBackend implements BackendRole {
  /// Set cards in the metadata of a frame file on this host, FITS or XISF,
  /// keeping its pixels and everything else it holds.
  Future<void> updateFrameCards(String filePath, List<FitsKeywordWrite> cards);

  /// Read a FITS file from this host's disk and return its decoded
  /// dimensions, display data, histogram, stats, and header metadata.
  Future<FitsReadResult> readFitsFile({required String filePath});

  /// Auto-stretch a raw mono `u16` image buffer to an 8-bit RGBA display
  /// buffer using the native MAD-based PixInsight screen-transfer-function.
  ///
  /// `data` is `width * height` u16 samples (one luminance plane); the result
  /// is `width * height * 4` RGBA8 bytes. Synchronous, so a widget build can
  /// compute it inline.
  Uint8List autoStretchImage({
    required int width,
    required int height,
    required List<int> data,
  });

  /// Render the linear FITS at [inputFits] into a viewable, auto-stretched PNG
  /// at [outputPng]: the Session Review workbench's preview of a
  /// finishing-artifact FITS (background-extraction / deconvolution /
  /// star-reduction passes write a linear FITS with no preview).
  Future<void> renderFinishingPreview({
    required String inputFits,
    required String outputPng,
  });

  /// Replace the executor's run configuration: [runConfigJson] is a whole
  /// native `RunConfig` as JSON, built from the operator's settings by
  /// `RunConfigSync`, the one sender. Throws with the executor's reason when
  /// it refuses the value; nothing changes then.
  Future<void> sequencerApplyRunConfig(String runConfigJson);
}

/// Why a host-local operation was refused where the rig is not this
/// process.
enum HostLocalOperation {
  updateFrameCards(
    'Frame metadata is written on the host that keeps the frame.',
  ),
  readFitsFile(
    'readFitsFile is host-local: a remote client cannot decode a FITS file '
    'on the host filesystem. Use getFitsDimensions for dimensions, or run '
    'this on the local backend.',
  ),
  autoStretchImage(
    'autoStretchImage is host-local: raw pixel buffers are not transferred '
    'over the network. Remote clients render the host-stretched RGBA.',
  ),
  renderFinishingPreview(
    'renderFinishingPreview is host-local: the finishing FITS and its '
    'preview PNG live on the host filesystem and cannot be rendered from a '
    'remote client.',
  ),
  sequencerApplyRunConfig(
    'The run configuration is applied by the imaging host, not a linked '
    'client.',
  );

  const HostLocalOperation(this.refusal);

  final String refusal;

  UnsupportedError get error => UnsupportedError(refusal);
}

extension HostLocalOrRefuse on HostLocalBackend? {
  /// This process's host-local operations, or [operation]'s refusal where
  /// the rig is not this process.
  HostLocalBackend orRefuse(HostLocalOperation operation) =>
      this ?? (throw operation.error);
}
