use crate::error::SkotiqError;
use rayon::prelude::*;
use skotiq_imaging::ImageData;

/// Stretch parameters for manual control
#[derive(Debug, Clone)]
pub struct StretchParamsApi {
    pub shadows: f64,
    pub highlights: f64,
    pub midtones: f64,
}

/// Auto-calculate stretch parameters for an image
pub async fn api_calculate_auto_stretch(
    file_path: String,
) -> Result<StretchParamsApi, SkotiqError> {
    use std::path::Path;

    let path = Path::new(&file_path);
    let (image_data, _header) = skotiq_imaging::read_frame(path)
        .map_err(|e| SkotiqError::ImageError(format!("Failed to read the image: {}", e)))?;

    let params = skotiq_imaging::auto_stretch_stf(&image_data);

    Ok(StretchParamsApi {
        shadows: params.shadows,
        highlights: params.highlights,
        midtones: params.midtones,
    })
}

/// Apply stretch to a FITS file and return display data
pub async fn api_apply_stretch(
    file_path: String,
    params: StretchParamsApi,
) -> Result<Vec<u8>, SkotiqError> {
    use std::path::Path;

    let path = Path::new(&file_path);
    let (image_data, _header) = skotiq_imaging::read_frame(path)
        .map_err(|e| SkotiqError::ImageError(format!("Failed to read the image: {}", e)))?;

    let stretch_params = skotiq_imaging::StretchParams {
        shadows: params.shadows,
        highlights: params.highlights,
        midtones: params.midtones,
    };

    let gray = skotiq_imaging::apply_stretch(&image_data, &stretch_params);
    Ok(crate::frame_display::gray_to_rgba(&gray))
}

/// Auto-stretch image for display. Returns RGBA (4 bytes per pixel, alpha=255).
fn auto_stretch_image(width: u32, height: u32, data: Vec<u16>) -> Vec<u8> {
    crate::frame_display::mono(&ImageData::from_u16(width, height, 1, &data)).rgba
}

/// Auto-stretch an interleaved RGB16 image for display, returning RGBA
/// (4 bytes per pixel, alpha=255).
///
/// Each channel is stretched independently with its own PixInsight MAD-based
/// Screen-Transfer-Function (the "Unlinked" mode that maximizes per-channel
/// contrast), mirroring the colour path the native capture pipeline uses. This
/// is the colour counterpart to [`auto_stretch_image`]; the OSC live-stacking /
/// Stack-and-Share display delegates here rather than reimplementing the STF in
/// Dart, so the curve is computed in exactly one place.
///
/// `data` must be `width * height * 3` u16 samples (interleaved R,G,B). A
/// mismatched length yields a fully black RGBA buffer of the correct size
/// (matching `apply_stretch_rgb_per_channel`'s defensive length guard).
fn auto_stretch_color_image(width: u32, height: u32, data: Vec<u16>) -> Vec<u8> {
    use skotiq_imaging::{apply_stretch_rgb_per_channel, auto_stretch_rgb};

    let pixel_count = (width as usize) * (height as usize);
    if data.len() != pixel_count * 3 {
        return vec![0u8; pixel_count * 4];
    }

    let (r_params, g_params, b_params) = auto_stretch_rgb(&data, width, height);
    let rgb8 = apply_stretch_rgb_per_channel(&data, width, height, &r_params, &g_params, &b_params);

    // Expand interleaved RGB8 → RGBA8 (opaque alpha) so the display layer
    // consumes the same 4-byte layout as the grayscale path.
    let mut rgba = vec![0u8; pixel_count * 4];
    rgba.par_chunks_exact_mut(4)
        .zip(rgb8.par_chunks_exact(3))
        .for_each(|(dst, src)| {
            dst[0] = src[0];
            dst[1] = src[1];
            dst[2] = src[2];
            dst[3] = 255;
        });
    rgba
}

/// Auto-stretch image for display
#[flutter_rust_bridge::frb(sync)]
pub fn api_auto_stretch_image(
    width: u32,
    height: u32,
    data: Vec<u16>,
) -> Result<Vec<u8>, SkotiqError> {
    Ok(auto_stretch_image(width, height, data))
}

/// Auto-stretch an interleaved RGB16 image for display.
///
/// The colour counterpart to [`api_auto_stretch_image`]: `data` is
/// `width * height * 3` u16 samples (interleaved R,G,B) and each channel is
/// stretched with its own PixInsight MAD-based STF ("Unlinked" mode). Returns
/// RGBA8 (4 bytes per pixel, alpha=255). OSC live-stacking / Stack-and-Share
/// display delegates here so the STF lives in one place (Rust) rather than being
/// reimplemented in Dart.
#[flutter_rust_bridge::frb(sync)]
pub fn api_auto_stretch_color_image(
    width: u32,
    height: u32,
    data: Vec<u16>,
) -> Result<Vec<u8>, SkotiqError> {
    Ok(auto_stretch_color_image(width, height, data))
}

#[cfg(test)]
mod auto_stretch_color_tests;
