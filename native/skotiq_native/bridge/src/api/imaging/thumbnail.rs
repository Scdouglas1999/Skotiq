use crate::error::SkotiqError;
use std::sync::OnceLock;

/// How many FITS thumbnails may be generated at the same time.
///
/// One generation holds the frame in memory twice: the raw FITS buffer plus the
/// `u16` copy it is converted into. For the ASI1600MM's 4656 x 3520 frames that
/// is 32.8 MB each, so a surface asking for a whole night's thumbnails at once
/// would start a hundred of those together and exhaust memory. Admitting four
/// at a time keeps a modern imaging laptop's cores busy while capping the
/// transient cost at roughly 260 MB.
const THUMBNAIL_GENERATION_CONCURRENCY: usize = 4;

fn thumbnail_generation_gate() -> &'static tokio::sync::Semaphore {
    static GATE: OnceLock<tokio::sync::Semaphore> = OnceLock::new();
    GATE.get_or_init(|| tokio::sync::Semaphore::new(THUMBNAIL_GENERATION_CONCURRENCY))
}

/// Generate thumbnail from FITS file
/// Returns JPEG-encoded thumbnail data (~512x512 pixels)
///
/// Async and off-thread on purpose. This reads the whole FITS off disk,
/// converts it to `u16`, downsamples, auto-stretches and JPEG-encodes it —
/// hundreds of milliseconds of blocking I/O and CPU for a full-frame CMOS
/// capture.
pub async fn api_generate_fits_thumbnail(
    file_path: String,
    max_size: u32,
) -> Result<Vec<u8>, SkotiqError> {
    let _permit = thumbnail_generation_gate()
        .acquire()
        .await
        .map_err(|e| SkotiqError::operation_failed(format!("Thumbnail gate closed: {}", e)))?;

    tokio::task::spawn_blocking(move || generate_fits_thumbnail_jpeg(&file_path, max_size))
        .await
        .map_err(|e| SkotiqError::operation_failed(format!("Thumbnail task join error: {}", e)))?
}

/// A grayscale JPEG of an 8-bit display preview, no larger than `max_size`.
fn encode_preview_jpeg(
    preview: &skotiq_imaging::ImageData,
    max_size: u32,
) -> Result<Vec<u8>, SkotiqError> {
    use image::ImageEncoder;
    let channels = preview.channels.max(1) as usize;
    let scale = preview
        .width
        .max(preview.height)
        .div_ceil(max_size.max(1))
        .max(1);
    let (w, h) = (
        (preview.width / scale).max(1),
        (preview.height / scale).max(1),
    );
    let mut gray = Vec::with_capacity((w * h) as usize);
    for y in 0..h {
        for x in 0..w {
            let at =
                ((y * scale) as usize * preview.width as usize + (x * scale) as usize) * channels;
            let pixel = &preview.bytes()[at..at + channels];
            gray.push(if channels >= 3 {
                ((77 * u32::from(pixel[0])
                    + 150 * u32::from(pixel[1])
                    + 29 * u32::from(pixel[2])
                    + 128)
                    >> 8) as u8
            } else {
                pixel[0]
            });
        }
    }
    let mut jpeg = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(std::io::Cursor::new(&mut jpeg), 85)
        .write_image(&gray, w, h, image::ColorType::L8)
        .map_err(|e| SkotiqError::image_error(format!("Failed to encode the preview: {e}")))?;
    Ok(jpeg)
}

/// The blocking body of [`api_generate_fits_thumbnail`]. Never call this from
/// an async context without `spawn_blocking`.
pub(super) fn generate_fits_thumbnail_jpeg(
    file_path: &str,
    max_size: u32,
) -> Result<Vec<u8>, SkotiqError> {
    use std::path::Path;

    let path = Path::new(file_path);
    // A stored preview is already stretched; only a full frame is stretched
    // here. A preview that cannot be read is no reason to fail: the frame is.
    match skotiq_imaging::read_frame_preview(path, max_size) {
        Ok(Some(preview)) => return encode_preview_jpeg(&preview, max_size),
        Ok(None) => {}
        Err(e) => tracing::debug!("No stored preview in {}: {}", file_path, e),
    }
    let (image_data, header) = skotiq_imaging::read_frame(path)
        .map_err(|e| SkotiqError::image_error(format!("Failed to read the image: {}", e)))?;
    if image_data.width == 0 || image_data.height == 0 {
        return Err(SkotiqError::image_error(format!(
            "Cannot generate thumbnail for empty FITS image {}x{}",
            image_data.width, image_data.height
        )));
    }
    if image_data.channels == 0 {
        return Err(SkotiqError::image_error(
            "Cannot generate thumbnail for FITS image with zero channels".to_string(),
        ));
    }
    if max_size == 0 {
        return Err(SkotiqError::invalid_parameter(
            "Thumbnail max_size must be greater than zero".to_string(),
        ));
    }
    if !image_data.holds_all_samples() {
        return Err(SkotiqError::image_error(format!(
            "Invalid FITS buffer length: {} bytes for a {}x{} image with {} channels",
            image_data.bytes().len(),
            image_data.width,
            image_data.height,
            image_data.channels
        )));
    }
    // A color mosaic is reduced by whole filter cells; sampling it pixel by
    // pixel would show whichever color the grid lands on.
    let cell = skotiq_imaging::read_color_filter_array(&header)
        .map_or(1, |filter| filter.cell_size() as u32);
    let preview = skotiq_imaging::thumbnail(&image_data, cell, max_size);
    encode_preview_jpeg(&preview, max_size)
}

#[cfg(test)]
mod fits_thumbnail_tests;
