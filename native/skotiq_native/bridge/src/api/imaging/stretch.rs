use crate::error::SkotiqError;
use skotiq_imaging::ImageData;

/// Auto-stretch image for display. Returns RGBA (4 bytes per pixel, alpha=255).
fn auto_stretch_image(width: u32, height: u32, data: Vec<u16>) -> Vec<u8> {
    crate::frame_display::mono(&ImageData::from_u16(width, height, 1, &data)).rgba
}

/// An interleaved RGB16 image (a stack, not a raw mosaic) for display, as
/// RGBA. `data` must be `width * height * 3` samples; any other length gives
/// a buffer of zeros, alpha included.
fn auto_stretch_color_image(width: u32, height: u32, data: Vec<u16>) -> Vec<u8> {
    let pixel_count = (width as usize) * (height as usize);
    if data.len() != pixel_count * 3 {
        return vec![0u8; pixel_count * 4];
    }
    crate::frame_display::rgb_to_rgba(&skotiq_imaging::display_rgb(&data, width, height))
}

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
