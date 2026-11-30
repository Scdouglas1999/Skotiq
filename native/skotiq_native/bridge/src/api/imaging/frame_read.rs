use super::exposure::ImageStatsResult;
use crate::error::SkotiqError;

/// Result from reading a FITS file
#[derive(Debug, Clone)]
pub struct FitsReadResult {
    pub width: u32,
    pub height: u32,
    pub bitpix: i32,
    pub display_data: Vec<u8>, // Always RGBA (width*height*4), alpha=255
    pub histogram: Vec<u32>,
    pub stats: ImageStatsResult,
    pub object_name: Option<String>,
    pub exposure_time: Option<f64>,
    pub filter: Option<String>,
    pub ra: Option<f64>,
    pub dec: Option<f64>,
    pub date_obs: Option<String>,
    pub bayer_pattern: Option<String>,
}

/// Result from reading FITS file linear pixel data.
/// This is intended for scientific workflows that require unstretched values.
#[derive(Debug, Clone)]
pub struct FitsLinearReadResult {
    pub width: u32,
    pub height: u32,
    pub bitpix: i32,
    pub linear_data: Vec<f64>,
    pub object_name: Option<String>,
    pub exposure_time: Option<f64>,
    pub filter: Option<String>,
    pub ra: Option<f64>,
    pub dec: Option<f64>,
    pub date_obs: Option<String>,
    pub bayer_pattern: Option<String>,
}

/// A frame file decoded for the screen at full resolution: its pixels through
/// the app's display stretch, with its histogram, statistics and header facts.
/// The decode runs on the blocking pool, so a 16-megapixel read and stretch
/// holds no async worker and no Dart isolate.
pub async fn api_read_fits_file(file_path: String) -> Result<FitsReadResult, SkotiqError> {
    tokio::task::spawn_blocking(move || read_fits_file_blocking(&file_path))
        .await
        .map_err(|e| SkotiqError::operation_failed(format!("Task join error: {e}")))?
}

fn read_fits_file_blocking(file_path: &str) -> Result<FitsReadResult, SkotiqError> {
    use std::path::Path;

    tracing::info!("Reading FITS file: {}", file_path);

    let path = Path::new(&file_path);
    if !path.exists() {
        return Err(SkotiqError::io_error(format!(
            "File not found: {}",
            file_path
        )));
    }

    let (image_data, header) = skotiq_imaging::read_frame(path)
        .map_err(|e| SkotiqError::image_error(format!("Failed to read the image: {}", e)))?;

    let object_name = header.get_string("OBJECT").map(|s| s.to_string());
    let exposure_time = skotiq_imaging::acquisition(&header).exposure_s;
    let filter = header.get_string("FILTER").map(|s| s.to_string());
    let ra = header.get_float("RA");
    let dec = header.get_float("DEC");
    let date_obs = header.get_string("DATE-OBS").map(|s| s.to_string());
    let bitpix = match image_data.pixel_type {
        skotiq_imaging::PixelType::U8 => 8,
        skotiq_imaging::PixelType::U16 => 16,
        skotiq_imaging::PixelType::U32 => 32,
        skotiq_imaging::PixelType::F32 => -32,
        skotiq_imaging::PixelType::F64 => -64,
    };
    let bayer_pattern = header.get_string("BAYERPAT").map(|s| s.to_string());

    let stats = skotiq_imaging::calculate_stats(&image_data);

    let display = crate::frame_display::for_file(&image_data, &header);

    tracing::info!(
        "FITS file loaded: {}x{}, {} pixels",
        image_data.width,
        image_data.height,
        image_data.width * image_data.height
    );

    Ok(FitsReadResult {
        width: image_data.width,
        height: image_data.height,
        bitpix,
        display_data: display.rgba,
        histogram: display.histogram,
        stats: ImageStatsResult {
            min: stats.min,
            max: stats.max,
            mean: stats.mean,
            median: stats.median,
            std_dev: stats.std_dev,
            // This load path does not run star detection, so neither HFR nor
            // eccentricity is measured here — honest None, not a fabricated 0.
            hfr: None,
            eccentricity: None,
            fwhm: None,
            star_count: 0,
        },
        object_name,
        exposure_time,
        filter,
        ra,
        dec,
        date_obs,
        bayer_pattern,
    })
}

/// Read a FITS file and return unstretched linear pixel values for science analysis.
pub async fn api_read_fits_linear_data(
    file_path: String,
) -> Result<FitsLinearReadResult, SkotiqError> {
    use std::path::Path;

    tracing::info!("Reading FITS linear data: {}", file_path);

    let path = Path::new(&file_path);
    if !path.exists() {
        return Err(SkotiqError::io_error(format!(
            "File not found: {}",
            file_path
        )));
    }

    let (image_data, header) = skotiq_imaging::read_frame(path)
        .map_err(|e| SkotiqError::image_error(format!("Failed to read the image: {}", e)))?;

    let object_name = header.get_string("OBJECT").map(|s| s.to_string());
    let exposure_time = skotiq_imaging::acquisition(&header).exposure_s;
    let filter = header.get_string("FILTER").map(|s| s.to_string());
    let ra = header.get_float("RA");
    let dec = header.get_float("DEC");
    let date_obs = header.get_string("DATE-OBS").map(|s| s.to_string());
    let bitpix = match image_data.pixel_type {
        skotiq_imaging::PixelType::U8 => 8,
        skotiq_imaging::PixelType::U16 => 16,
        skotiq_imaging::PixelType::U32 => 32,
        skotiq_imaging::PixelType::F32 => -32,
        skotiq_imaging::PixelType::F64 => -64,
    };
    let bayer_pattern = header.get_string("BAYERPAT").map(|s| s.to_string());
    let linear_data = image_data.samples_f64();

    Ok(FitsLinearReadResult {
        width: image_data.width,
        height: image_data.height,
        bitpix,
        linear_data,
        object_name,
        exposure_time,
        filter,
        ra,
        dec,
        date_obs,
        bayer_pattern,
    })
}

/// Square cutouts of a mono frame file, `2 * half + 1` pixels on a side,
/// centered on each (`centers_x[i]`, `centers_y[i]`) (0-based, row 0 = first
/// stored row), concatenated in that order. A center whose cutout leaves the
/// image is refused.
pub async fn api_read_frame_cutouts(
    file_path: String,
    centers_x: Vec<i32>,
    centers_y: Vec<i32>,
    half: u32,
) -> Result<Vec<f64>, SkotiqError> {
    tokio::task::spawn_blocking(move || {
        if centers_x.len() != centers_y.len() {
            return Err(SkotiqError::invalid_parameter(
                "cutout coordinates must have the same length".to_string(),
            ));
        }
        let centers: Vec<_> = centers_x.into_iter().zip(centers_y).collect();
        skotiq_imaging::read_frame_cutouts(std::path::Path::new(&file_path), &centers, half)
            .map_err(|e| SkotiqError::image_error(format!("Failed to read image cutouts: {e}")))
    })
    .await
    .map_err(|e| SkotiqError::operation_failed(format!("Task join error: {e}")))?
}

#[cfg(test)]
mod linear_decode_tests;
