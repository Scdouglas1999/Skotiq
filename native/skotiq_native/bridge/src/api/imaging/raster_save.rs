use crate::error::SkotiqError;

/// Save image as PNG (16-bit preserving, lossless)
pub async fn api_save_png_file(
    file_path: String,
    width: u32,
    height: u32,
    data: Vec<u16>,
) -> Result<(), SkotiqError> {
    use std::path::Path;

    tracing::info!("Saving PNG file: {}", file_path);

    let image_data = skotiq_imaging::ImageData::from_u16(width, height, 1, &data);

    let path = Path::new(&file_path);
    skotiq_imaging::write_raster(path, &image_data, skotiq_imaging::RasterFormat::Png)
        .map_err(|e| SkotiqError::image_error(format!("Failed to write PNG: {}", e)))?;

    tracing::info!("PNG file saved: {}", file_path);
    Ok(())
}

/// Save an 8-bit RGBA buffer as a PNG, preserving color and alpha losslessly.
///
/// Unlike [`api_save_png_file`] (which takes a mono `u16` buffer and is meant
/// for raw/linear single-channel data), this accepts an already-finalized
/// 8-bit RGBA image — the auto-stretched result the share-card / export path
/// produces. Routing that through the mono path would discard color, and
/// round-tripping it through the Dart `image` package re-encodes/re-decodes the
/// pixels unnecessarily. The alpha channel is written verbatim so transparent
/// regions (e.g. a watermark composited with partial opacity) survive.
///
/// The caller guarantees `rgba.len() == width * height * 4`. A mismatch is a
/// programming error upstream (wrong stride, truncated buffer); we surface it
/// as [`SkotiqError::image_error`] rather than silently truncating or
/// padding, which would write a corrupt/garbage image that looks plausible.
pub async fn api_save_rgba_png_file(
    file_path: String,
    width: u32,
    height: u32,
    rgba: Vec<u8>,
) -> Result<(), SkotiqError> {
    tracing::info!("Saving RGBA PNG file: {} ({}x{})", file_path, width, height);
    write_rgba(
        &file_path,
        width,
        height,
        rgba,
        skotiq_imaging::RasterFormat::Png,
    )?;
    tracing::info!("RGBA PNG file saved: {}", file_path);
    Ok(())
}

/// Save an 8-bit RGBA buffer as a JPEG, flattening alpha onto black.
///
/// Companion to [`api_save_rgba_png_file`] for the lossy export path. JPEG has
/// no alpha channel, so each pixel is composited over opaque black
/// (`out = src * alpha / 255`): transparent regions render black instead of
/// leaking whatever color bytes sit under a transparent pixel.
///
/// Length validation matches [`api_save_rgba_png_file`]: a mismatch is an
/// upstream bug and is surfaced as [`SkotiqError::image_error`].
pub async fn api_save_rgba_jpeg_file(
    file_path: String,
    width: u32,
    height: u32,
    rgba: Vec<u8>,
    quality: u8,
) -> Result<(), SkotiqError> {
    tracing::info!(
        "Saving RGBA JPEG file: {} ({}x{}, quality: {})",
        file_path,
        width,
        height,
        quality
    );
    write_rgba(
        &file_path,
        width,
        height,
        rgba,
        skotiq_imaging::RasterFormat::Jpeg { quality },
    )?;
    tracing::info!("RGBA JPEG file saved: {}", file_path);
    Ok(())
}

/// An 8-bit RGBA buffer written as `format`.
fn write_rgba(
    file_path: &str,
    width: u32,
    height: u32,
    rgba: Vec<u8>,
    format: skotiq_imaging::RasterFormat,
) -> Result<(), SkotiqError> {
    let image = skotiq_imaging::ImageData {
        width,
        height,
        channels: 4,
        pixel_type: skotiq_imaging::PixelType::U8,
        data: rgba,
        range: skotiq_imaging::SampleRange::of(skotiq_imaging::PixelType::U8),
    };
    skotiq_imaging::write_raster(std::path::Path::new(file_path), &image, format)
        .map_err(|e| SkotiqError::image_error(format!("Failed to write {file_path}: {e}")))
}

#[cfg(test)]
mod rgba_save_tests;
