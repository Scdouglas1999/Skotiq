import 'dart:async';
import 'dart:typed_data';

import '../backend/skotiq_backend.dart';
import '../models/imaging/imaging_models.dart';
import '../backend/remote_host.dart';
import '../models/backend/backend_types.dart';
import '../utils/logging_service.dart';

/// Publishes JPEG-first capture previews and loads host raw data in the background.
class CapturePreviewPublisher {
  CapturePreviewPublisher({
    required SkotiqBackend Function() backend,
    required CapturedImageData? Function() shown,
    required void Function(CapturedImageData image) show,
    required void Function(ImageStats? stats) showStats,
  }) : _backend = backend,
       _shown = shown,
       _show = show,
       _showStats = showStats;

  final SkotiqBackend Function() _backend;
  final CapturedImageData? Function() _shown;
  final void Function(CapturedImageData image) _show;
  final void Function(ImageStats? stats) _showStats;

  int _generation = 0;

  /// Show [preview] immediately, then fetch raw pixels when supported.
  ///
  /// [loadRaw] false keeps the preview to its JPEG: a linked client following
  /// the imaging host's frames does not download every frame's full raw
  /// pixels over the link.
  void publish(
    CapturedImageData preview,
    String deviceId, {
    bool loadRaw = true,
  }) {
    final generation = ++_generation;
    final backend = _backend();
    final source = backend.hostPlace.isLinked
        ? CapturePreviewSource.remote
        : CapturePreviewSource.local;
    final scheduleRaw = loadRaw && backend.hostPlace != HostPlace.none;

    final withSource = preview.copyWith(
      previewSource: source,
      rawLoadStatus: scheduleRaw ? RawLoadStatus.loading : RawLoadStatus.idle,
      clearRawU16: true,
    );

    _show(withSource);
    // An autofocus or solve frame is shown, but its numbers are not the
    // night's: the sub-quality badge and the narrator read these stats as the
    // latest light frame's.
    if (!withSource.isUtilityFrame) {
      _showStats(withSource.stats);
    }

    if (!scheduleRaw) {
      return;
    }

    unawaited(
      _loadRawInBackground(
        expectedBackend: backend,
        generation: generation,
        deviceId: deviceId,
        capturedAt: withSource.capturedAt,
        expectedWidth: withSource.width,
        expectedHeight: withSource.height,
      ),
    );
  }

  /// Cancel in-flight raw loads (e.g. new capture starting).
  void cancelPending() {
    _generation++;
  }

  Future<void> _loadRawInBackground({
    required SkotiqBackend expectedBackend,
    required int generation,
    required String deviceId,
    required DateTime capturedAt,
    required int expectedWidth,
    required int expectedHeight,
  }) async {
    try {
      final rawList = await expectedBackend.getLastRawImageData(deviceId);

      if (generation != _generation ||
          !identical(_backend(), expectedBackend)) {
        return;
      }

      final current = _shown();
      if (current == null || current.capturedAt != capturedAt) {
        return;
      }

      if (rawList.isEmpty) {
        _show(current.copyWith(rawLoadStatus: RawLoadStatus.failed));
        return;
      }

      // getLastRawImageData returns u16 samples, one per pixel, from both the
      // native bridge and the network backend.
      final expectedPixels = expectedWidth * expectedHeight;
      if (rawList.length != expectedPixels) {
        Log.warning(
          '[CapturePreview] Raw sample count ${rawList.length} does not match '
          '${expectedWidth}x$expectedHeight ($expectedPixels pixels)',
          source: 'CapturePreview',
        );
        _show(current.copyWith(rawLoadStatus: RawLoadStatus.failed));
        return;
      }

      final rawU16 = rawList is Uint16List
          ? rawList
          : Uint16List.fromList(rawList);

      _show(
        current.copyWith(rawU16: rawU16, rawLoadStatus: RawLoadStatus.ready),
      );
    } catch (e, st) {
      Log.warning(
        '[CapturePreview] Background raw load failed: $e',
        source: 'CapturePreview',
        error: e,
        stackTrace: st,
      );

      if (generation != _generation ||
          !identical(_backend(), expectedBackend)) {
        return;
      }

      final current = _shown();
      if (current == null || current.capturedAt != capturedAt) {
        return;
      }

      // Keep JPEG preview; only mark raw as unavailable.
      _show(current.copyWith(rawLoadStatus: RawLoadStatus.failed));
    }
  }
}

CapturedImageData capturedImageDataFromResult({
  required CapturedImageResult capturedImage,
  required ExposureSettings settings,
  required DateTime capturedAt,
  String? targetName,
  String? filePath,
  CapturePreviewSource previewSource = CapturePreviewSource.local,
  FramePurpose purpose = FramePurpose.capture,
  int? purposeStep,
  int? purposeSteps,
  bool starsCounted = false,
}) {
  return CapturedImageData(
    width: capturedImage.width,
    height: capturedImage.height,
    // The native and remote paths hand over a fresh Uint8List nobody else
    // holds; copying it again cost the UI isolate 40 ms at 26 MP and 100 ms
    // at 61 MP per frame.
    displayData: switch (capturedImage.displayData) {
      final Uint8List bytes => bytes,
      final other => Uint8List.fromList(other),
    },
    histogram: capturedImage.histogram,
    stats: imageStatsFromResult(
      capturedImage.stats,
      starsCounted: starsCounted,
    ),
    capturedAt: capturedAt,
    settings: settings,
    targetName: targetName,
    filePath: filePath,
    isColor: capturedImage.isColor,
    previewSource: previewSource,
    purpose: purpose,
    purposeStep: purposeStep,
    purposeSteps: purposeSteps,
  );
}

/// A frame's statistics as the native decoder measured them. The decoder
/// measures no sky background, background noise or signal-to-noise ratio, so
/// those stay empty.
///
/// [starsCounted] says the star detector ran on the frame, as it does on every
/// camera capture, so a count of 0 means no stars. A frame read from a file
/// reports 0 without counting, which leaves the count unknown.
ImageStats imageStatsFromResult(
  ImageStatsResult stats, {
  bool starsCounted = false,
}) {
  return ImageStats(
    min: stats.min,
    max: stats.max,
    mean: stats.mean,
    median: stats.median,
    stdDev: stats.stdDev,
    hfr: stats.hfr,
    fwhm: stats.fwhm,
    eccentricity: stats.eccentricity,
    starCount: starsCounted || stats.starCount > 0 ? stats.starCount : null,
  );
}
