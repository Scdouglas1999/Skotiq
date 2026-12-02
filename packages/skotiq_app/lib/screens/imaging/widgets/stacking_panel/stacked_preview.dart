part of '../stacking_panel.dart';

/// Displays the u16 stacked preview image, converting it to an 8-bit
/// displayable format off the UI thread.
///
/// The conversion is the app's shared auto-stretch ([stretchAsync], normally
/// `LocalLiveStackingService.renderStackPreviewRgba` /
/// `stretchStackPreviewAsync` → the Rust progressive EAA STF with parallel
/// area downsampling), so the
/// preview shows the star field and reveals faint signal as frames stack
/// without blocking the Flutter UI isolate.
class _StackedPreview extends StatefulWidget {
  final Uint16List previewData;
  final int width;
  final int height;
  final int channels;
  final StackedPreviewStretchAsync stretchAsync;
  final String? filterKey;
  final SkotiqColors colors;

  const _StackedPreview({
    required this.previewData,
    required this.width,
    required this.height,
    required this.channels,
    required this.stretchAsync,
    this.filterKey,
    required this.colors,
  });

  static const int _thumbnailMaxDimension = 640;

  @override
  State<_StackedPreview> createState() => _StackedPreviewState();
}

class _StackedPreviewState extends State<_StackedPreview> {
  ui.Image? _displayImage;
  bool _isDecoding = false;
  bool _pendingRebuild = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _scheduleBuild();
  }

  @override
  void didUpdateWidget(_StackedPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.previewData, oldWidget.previewData) ||
        widget.width != oldWidget.width ||
        widget.height != oldWidget.height ||
        widget.channels != oldWidget.channels ||
        widget.filterKey != oldWidget.filterKey ||
        widget.stretchAsync != oldWidget.stretchAsync) {
      _scheduleBuild();
    }
  }

  @override
  void dispose() {
    _generation++;
    _displayImage?.dispose();
    super.dispose();
  }

  void _scheduleBuild() {
    _generation++;
    if (_isDecoding) {
      _pendingRebuild = true;
      return;
    }
    unawaited(_buildDisplayImage());
  }

  Future<void> _buildDisplayImage() async {
    _isDecoding = true;
    _pendingRebuild = false;
    final gen = _generation;

    final data = widget.previewData;
    final w = widget.width;
    final h = widget.height;
    final pixelCount = w * h;

    if (pixelCount <= 0) {
      _isDecoding = false;
      return;
    }

    // Sanity check: the buffer must carry the samples the channel layout
    // claims before it is handed to the native stretch.
    final samplesPerPixel = widget.channels == 3 ? 3 : 1;
    if (data.length < pixelCount * samplesPerPixel) {
      _isDecoding = false;
      return;
    }

    try {
      final StretchedPreviewFrame stretched = await widget.stretchAsync(
        width: w,
        height: h,
        data: data,
        channels: samplesPerPixel,
        maxDimension: _StackedPreview._thumbnailMaxDimension,
        filterKey: widget.filterKey,
      );
      if (!mounted || gen != _generation) return;

      final outW = stretched.width;
      final outH = stretched.height;
      final expectedBytes = outW * outH * 4;
      if (outW <= 0 || outH <= 0 || stretched.rgba.length < expectedBytes) {
        Log.warning(
          '[StackingPanel] Stretched preview is ${stretched.rgba.length} '
          'bytes, expected $expectedBytes',
          source: 'StackingPanel',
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
        return;
      }
      setState(() {
        _displayImage?.dispose();
        _displayImage = frame.image;
      });
    } catch (e) {
      Log.warning(
        '[StackingPanel] Error building preview image: $e',
        source: 'StackingPanel',
        error: e,
      );
    } finally {
      _isDecoding = false;
      if (mounted && _pendingRebuild) {
        _pendingRebuild = false;
        unawaited(_buildDisplayImage());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_displayImage == null) {
      return Container(
        height: 180,
        decoration: BoxDecoration(
          color: widget.colors.surfaceAlt,
          borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 20,
                height: 20,
                child: SkotiqMark(motion: SkotiqMarkMotion.loading, size: 20),
              ),
              const SizedBox(height: 8),
              Text(
                'Rendering preview...',
                style: SkotiqTypography.caption.copyWith(
                  color: widget.colors.textMuted,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
        child: AspectRatio(
          aspectRatio: widget.width / widget.height,
          child: RawImage(
            image: _displayImage,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
          ),
        ),
      ),
    );
  }
}
