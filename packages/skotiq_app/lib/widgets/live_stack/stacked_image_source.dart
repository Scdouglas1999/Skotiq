import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// Renders a u16 stacked buffer to display-ready RGBA8.
///
/// `channels` is `1` (luminance plane) or `3` (interleaved RGB16). Kept for
/// test overrides and callers that expect a synchronous signature; production
/// rendering goes through [stackedPreviewStretchAsyncProvider] so stretching
/// and downscaling run off the Flutter UI thread in Rust.
typedef StackedPreviewStretch = Uint8List Function({
  required int width,
  required int height,
  required List<int> data,
  required int channels,
});

/// Async, off-UI-thread preview stretcher with optional native downscaling.
typedef StackedPreviewStretchAsync = Future<StretchedPreviewFrame> Function({
  required int width,
  required int height,
  required Uint16List data,
  required int channels,
  int maxDimension,
  String? filterKey,
});

final _defaultSyncPreviewStretchProvider = Provider<StackedPreviewStretch>(
  (ref) => stretchStackPreview,
);

/// Injection point for [StackedPreviewStretch]; overridden in tests so the
/// preview can be exercised without the native library.
final stackedPreviewStretchProvider = Provider<StackedPreviewStretch>(
  (ref) => ref.watch(_defaultSyncPreviewStretchProvider),
);

/// Production off-UI-thread stretcher for live stack canvases and previews.
///
/// When [stackedPreviewStretchProvider] has not been overridden (production),
/// this runs entirely off the Flutter UI isolate on the Rust worker thread pool
/// with Rayon parallel area downscaling (and zero-u16-copy cached native
/// F32 progressive rendering when a local [filterKey] stack slot is available).
/// When a widget test overrides [stackedPreviewStretchProvider], this seamlessly
/// delegates to that test override.
final stackedPreviewStretchAsyncProvider = Provider<StackedPreviewStretchAsync>(
  (ref) {
    final syncStretch = ref.watch(stackedPreviewStretchProvider);
    final defaultSyncStretch = ref.watch(_defaultSyncPreviewStretchProvider);
    if (!identical(syncStretch, defaultSyncStretch)) {
      return ({
        required int width,
        required int height,
        required Uint16List data,
        required int channels,
        int maxDimension = 2048,
        String? filterKey,
      }) async {
        final rgba = syncStretch(
          width: width,
          height: height,
          data: data,
          channels: channels,
        );
        return StretchedPreviewFrame(
          width: width,
          height: height,
          channels: channels,
          rgba: rgba,
        );
      };
    }

    final service = ref.watch(liveStackingServiceProvider);
    return ({
      required int width,
      required int height,
      required Uint16List data,
      required int channels,
      int maxDimension = 2048,
      String? filterKey,
    }) async {
      // The native render reads this machine's stacker; a linked client's
      // stack is the host's, so it stretches the buffer it was sent.
      if (service is LocalLiveStackingService &&
          filterKey != null &&
          filterKey.isNotEmpty) {
        try {
          return await service.renderStackPreviewRgba(
            filterKey: filterKey,
            maxDimension: maxDimension,
          );
        } catch (error) {
          Log.debug(
            'Native live stack RGBA preview fell back to buffer stretch for '
            '$filterKey: $error',
            source: 'StackedPreview',
          );
        }
      }
      return stretchStackPreviewAsync(
        width: width,
        height: height,
        data: data,
        channels: channels,
        maxDimension: maxDimension,
      );
    };
  },
);

/// Turns the stacker's u16 buffer into a drawable image completely off the UI
/// thread (async Rust progressive EAA STF + parallel area downsampling + async
/// Skia RGBA decode) with coalesced updates so rapid frames never drop or pile
/// up.
class StackedImageSource extends StatefulWidget {
  const StackedImageSource({
    super.key,
    required this.data,
    required this.width,
    required this.height,
    required this.channels,
    this.stretch,
    this.stretchAsync,
    this.filterKey,
    this.revision = 0,
    this.maxDimension = 2048,
    required this.colors,
    required this.builder,
  }) : assert(
          stretch != null || stretchAsync != null,
          'Either stretch or stretchAsync must be provided',
        );

  final Uint16List data;
  final int width;
  final int height;
  final int channels;
  final StackedPreviewStretch? stretch;
  final StackedPreviewStretchAsync? stretchAsync;
  final String? filterKey;
  final int revision;
  final int maxDimension;
  final SkotiqColors colors;
  final Widget Function(BuildContext context, ui.Image image) builder;

  @override
  State<StackedImageSource> createState() => _StackedImageSourceState();
}

class _StackedImageSourceState extends State<StackedImageSource> {
  ui.Image? _image;
  bool _decoding = false;
  bool _pendingRebuild = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _scheduleBuild();
  }

  @override
  void didUpdateWidget(StackedImageSource oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.data, oldWidget.data) ||
        widget.width != oldWidget.width ||
        widget.height != oldWidget.height ||
        widget.channels != oldWidget.channels ||
        widget.filterKey != oldWidget.filterKey ||
        widget.revision != oldWidget.revision ||
        widget.maxDimension != oldWidget.maxDimension ||
        widget.stretch != oldWidget.stretch ||
        widget.stretchAsync != oldWidget.stretchAsync) {
      _scheduleBuild();
    }
  }

  @override
  void dispose() {
    _generation++;
    _image?.dispose();
    super.dispose();
  }

  void _scheduleBuild() {
    _generation++;
    if (_decoding) {
      _pendingRebuild = true;
      return;
    }
    unawaited(_build());
  }

  Future<void> _build() async {
    _decoding = true;
    _pendingRebuild = false;
    final gen = _generation;

    final int w = widget.width;
    final int h = widget.height;
    final int pixels = w * h;
    final int samples = widget.channels == 3 ? 3 : 1;
    if (pixels <= 0 || widget.data.length < pixels * samples) {
      _decoding = false;
      return;
    }
    try {
      final StretchedPreviewFrame stretched;
      if (widget.stretchAsync != null) {
        stretched = await widget.stretchAsync!(
          width: w,
          height: h,
          data: widget.data,
          channels: samples,
          maxDimension: widget.maxDimension,
          filterKey: widget.filterKey,
        );
      } else {
        final rgba = widget.stretch!(
          width: w,
          height: h,
          data: widget.data,
          channels: samples,
        );
        stretched = StretchedPreviewFrame(
          width: w,
          height: h,
          channels: samples,
          rgba: rgba,
        );
      }

      if (!mounted || gen != _generation) return;

      final outW = stretched.width;
      final outH = stretched.height;
      final expectedBytes = outW * outH * 4;
      if (outW <= 0 || outH <= 0 || stretched.rgba.length < expectedBytes) {
        Log.warning(
          '[LiveStackCanvas] Stretched stack is ${stretched.rgba.length} '
          'bytes, expected $expectedBytes',
          source: 'LiveStackCanvas',
        );
        return;
      }

      final buffer = await ui.ImmutableBuffer.fromUint8List(stretched.rgba);
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: outW,
        height: outH,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      final codec = await descriptor.instantiateCodec();
      final frame = await codec.getNextFrame();
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();

      if (!mounted || gen != _generation) {
        frame.image.dispose();
      } else {
        setState(() {
          _image?.dispose();
          _image = frame.image;
        });
      }
    } catch (error) {
      Log.warning(
        '[LiveStackCanvas] Error building the stacked image: $error',
        source: 'LiveStackCanvas',
        error: error,
      );
    } finally {
      _decoding = false;
      if (mounted && _pendingRebuild) {
        _pendingRebuild = false;
        unawaited(_build());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) {
      return Container(
        color: widget.colors.isRedNight
            ? widget.colors.background
            : SkotiqColors.dark.background,
        child: Center(
          child: SkotiqImageSurface(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: SkotiqMark(motion: SkotiqMarkMotion.loading, size: 20),
                ),
                const SizedBox(height: SkotiqTokens.spaceSm),
                Builder(
                  builder: (BuildContext inner) => Text(
                    'Rendering the stack…',
                    style: SkotiqTypography.caption.copyWith(
                      color: inner.skotiqColors.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return widget.builder(context, image);
  }
}
