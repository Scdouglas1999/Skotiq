part of '../node_progress_panels.dart';

class _StarZoomPanel extends StatelessWidget {
  final SkotiqColors colors;
  final List<StarCrop> starCrops;
  final int currentIndex;
  final bool isRefreshing;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onRefresh;

  const _StarZoomPanel({
    required this.colors,
    required this.starCrops,
    required this.currentIndex,
    this.isRefreshing = false,
    required this.onPrevious,
    required this.onNext,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final crop = starCrops.isNotEmpty && currentIndex < starCrops.length
        ? starCrops[currentIndex]
        : null;

    return Container(
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
        border: Border.all(color: colors.border),
        boxShadow: [
          BoxShadow(
            // absolute: drop-shadow scrim (theme-independent)
            color: ImageOverlayColors.shadow.withValues(alpha: 0.3),
            blurRadius: 4,
            offset: const Offset(1, 1),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              color: colors.surfaceAlt,
              borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(SkotiqTokens.radiusXs)),
            ),
            child: crop != null
                ? _buildStarImage(crop)
                : Center(
                    child: Icon(SkotiqIcons.star,
                        size: 24, color: colors.textMuted),
                  ),
          ),
          Container(
            width: 80,
            padding: const EdgeInsets.symmetric(vertical: 2),
            decoration: BoxDecoration(
              color: colors.surfaceAlt,
              borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(SkotiqTokens.radiusXs)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _buildNavButton(
                  icon: SkotiqIcons.chevronLeft,
                  onTap: starCrops.length > 1 ? onPrevious : null,
                ),
                Text(
                  '${currentIndex + 1}/${starCrops.length}',
                  style: TextStyle(
                      fontSize: SkotiqTypography.fontSize9,
                      color: colors.textMuted),
                ),
                _buildNavButton(
                  icon: SkotiqIcons.chevronRight,
                  onTap: starCrops.length > 1 ? onNext : null,
                ),
                if (isRefreshing)
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: SkotiqSpinner(size: 12, color: colors.primary),
                  )
                else
                  _buildNavButton(
                    icon: SkotiqIcons.refresh,
                    onTap: onRefresh,
                    size: 12,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavButton({
    required IconData icon,
    VoidCallback? onTap,
    double size = 14,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Icon(
        icon,
        size: size,
        color: onTap != null
            ? colors.textSecondary
            : colors.textMuted.withValues(alpha: 0.3),
      ),
    );
  }

  Widget _buildStarImage(StarCrop crop) {
    try {
      final pixels = crop.pixels;
      if (pixels.isEmpty) {
        return Center(
            child: Icon(SkotiqIcons.error, size: 24, color: colors.textMuted));
      }

      final rgbaPixels = <int>[];
      for (final pixel in pixels) {
        rgbaPixels.add(pixel); // R
        rgbaPixels.add(pixel); // G
        rgbaPixels.add(pixel); // B
        rgbaPixels.add(255); // A
      }

      return ClipRRect(
        borderRadius: const BorderRadius.vertical(
            top: Radius.circular(SkotiqTokens.radiusXs)),
        child: Image.memory(
          _createBmpFromRgba(rgbaPixels, crop.width, crop.height),
          width: 80,
          height: 80,
          fit: BoxFit.contain,
          gaplessPlayback: true,
        ),
      );
    } catch (e) {
      return Center(
          child: Icon(SkotiqIcons.error, size: 24, color: colors.textMuted));
    }
  }

  /// Create a simple BMP image from RGBA pixel data
  static Uint8List _createBmpFromRgba(
      List<int> rgbaPixels, int width, int height) {
    // BMP header (54 bytes) + pixel data
    final rowSize =
        ((width * 3 + 3) ~/ 4) * 4; // Row size must be multiple of 4
    final imageSize = rowSize * height;
    final fileSize = 54 + imageSize;

    final bmp = Uint8List(fileSize);
    final data = ByteData.view(bmp.buffer);

    // BMP file header (14 bytes)
    bmp[0] = 0x42; // 'B'
    bmp[1] = 0x4D; // 'M'
    data.setUint32(2, fileSize, Endian.little);
    data.setUint32(10, 54, Endian.little); // Pixel data offset

    // DIB header (40 bytes)
    data.setUint32(14, 40, Endian.little); // Header size
    data.setInt32(18, width, Endian.little);
    data.setInt32(22, -height, Endian.little); // Negative for top-down
    data.setUint16(26, 1, Endian.little); // Planes
    data.setUint16(28, 24, Endian.little); // Bits per pixel
    data.setUint32(34, imageSize, Endian.little);

    // Pixel data (BGR format)
    int offset = 54;
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final idx = (y * width + x) * 4;
        if (idx + 2 < rgbaPixels.length) {
          bmp[offset++] = rgbaPixels[idx + 2]; // B
          bmp[offset++] = rgbaPixels[idx + 1]; // G
          bmp[offset++] = rgbaPixels[idx]; // R
        } else {
          offset += 3;
        }
      }
      // Padding
      while (offset % 4 != 54 % 4 && offset < fileSize) {
        bmp[offset++] = 0;
      }
    }

    return bmp;
  }
}
