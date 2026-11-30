use crate::error::SkotiqError;
use skotiq_imaging::ImageData;

/// Calibrate a light frame file with the masters at the given paths
/// ([`LightCalibration`](skotiq_processing::post_session::LightCalibration))
/// and write the result to `output_path`. An absent or empty master path
/// skips that correction.
///
/// A frame keeps the light's sample format: a float light gives a float
/// frame, any other a 16-bit one. Either carries the frame's automatic output
/// pedestal (PixInsight's WBPP default for lights), stated in a `PEDESTAL`
/// card when there is one. A raster has no header to state it, so it gets the
/// zero-based samples.
pub fn api_calibrate_image_file(
    light_path: String,
    dark_path: Option<String>,
    flat_path: Option<String>,
    bias_path: Option<String>,
    output_path: String,
) -> Result<(), SkotiqError> {
    use std::path::Path;

    let light_result = skotiq_imaging::read_image(Path::new(&light_path)).map_err(|e| {
        SkotiqError::image_error(format!(
            "Failed to read light frame '{}': {}",
            light_path, e
        ))
    })?;
    let calibrated = calibrate_light(
        &light_result.image,
        &light_result.header,
        &dark_path,
        &flat_path,
        &bias_path,
    )?;
    if calibrated.already_calibrated {
        return Err(SkotiqError::image_error(format!(
            "'{light_path}' is already calibrated (its header says so), so it was not calibrated again"
        )));
    }
    let float_light = matches!(
        light_result.image.pixel_type,
        skotiq_imaging::PixelType::F32 | skotiq_imaging::PixelType::F64
    );

    // A raster name gets a raster; any other name the frame format it names,
    // carrying the light's header with its card order and comments.
    let out = Path::new(&output_path);
    match skotiq_imaging::RasterFormat::from_path(out) {
        Some(format) => {
            let zero_based = if float_light {
                std::borrow::Cow::Borrowed(&calibrated.image)
            } else {
                calibrated.image.converted_to(
                    skotiq_imaging::PixelType::U16,
                    skotiq_imaging::SampleRange::ADU,
                )
            };
            skotiq_imaging::write_raster(out, &zero_based, format).map_err(|e| {
                SkotiqError::image_error(format!("Failed to write the calibrated image: {e}"))
            })?;
        }
        None => {
            let mut header = light_result.header;
            header.set_string("CALSTAT", "calibrated by Skotiq");
            skotiq_imaging::calibration::state_pedestal(
                &mut header,
                f64::from(calibrated.pedestal),
            );
            let calibrated = if float_light {
                calibrated.with_pedestal()
            } else {
                calibrated.sixteen_bit
            };
            for (card, path) in [
                ("DARKFILE", &dark_path),
                ("FLATFILE", &flat_path),
                ("BIASFILE", &bias_path),
            ] {
                if let Some(path) = path.as_deref().filter(|p| !p.is_empty()) {
                    header.set_string(card, path);
                }
            }
            skotiq_imaging::write_frame(out, &calibrated, &header).map_err(|e| {
                SkotiqError::image_error(format!("Failed to write the calibrated frame: {e}"))
            })?;
        }
    }

    tracing::info!(
        "Calibrated image saved to: {} (dark={}, flat={}, bias={})",
        output_path,
        dark_path
            .as_ref()
            .map_or("none", |p| if p.is_empty() { "none" } else { p.as_str() }),
        flat_path
            .as_ref()
            .map_or("none", |p| if p.is_empty() { "none" } else { p.as_str() }),
        bias_path
            .as_ref()
            .map_or("none", |p| if p.is_empty() { "none" } else { p.as_str() }),
    );

    Ok(())
}

/// A single-plane light's calibrated 16-bit samples and the output pedestal,
/// in ADU, they carry (0 for none).
pub struct ApiCalibratedPixels {
    pub width: u32,
    pub height: u32,
    pub data: Vec<u16>,
    pub pedestal: f64,
}

/// The single-plane light at `light_path` calibrated with the masters at the
/// given paths, by the same rule as [`api_calibrate_image_file`]. A light
/// whose header says it is already calibrated comes back as it is.
pub fn api_calibrated_light_pixels(
    light_path: String,
    dark_path: Option<String>,
    flat_path: Option<String>,
    bias_path: Option<String>,
) -> Result<ApiCalibratedPixels, SkotiqError> {
    let read = skotiq_imaging::read_image(std::path::Path::new(&light_path)).map_err(|e| {
        SkotiqError::image_error(format!("Failed to read light frame '{light_path}': {e}"))
    })?;
    if read.image.channels != 1 {
        return Err(SkotiqError::image_error(format!(
            "'{light_path}' has {} channels; a single-plane light was expected",
            read.image.channels
        )));
    }
    let calibrated = calibrate_light(
        &read.image,
        &read.header,
        &dark_path,
        &flat_path,
        &bias_path,
    )?;
    let data = calibrated.sixteen_bit.as_u16().ok_or_else(|| {
        SkotiqError::image_error(
            "Failed to extract u16 pixel data from calibrated image".to_string(),
        )
    })?;
    Ok(ApiCalibratedPixels {
        width: read.image.width,
        height: read.image.height,
        data,
        pedestal: f64::from(calibrated.pedestal),
    })
}

fn calibrate_light(
    light: &ImageData,
    header: &skotiq_imaging::FitsHeader,
    dark_path: &Option<String>,
    flat_path: &Option<String>,
    bias_path: &Option<String>,
) -> Result<skotiq_processing::post_session::CalibratedLight, SkotiqError> {
    skotiq_processing::post_session::LightCalibration::load(dark_path, flat_path, bias_path)
        .and_then(|masters| masters.apply(light, header, None))
        .map_err(SkotiqError::image_error)
}

#[cfg(test)]
mod calibrate_header_carry_over_tests;

#[cfg(test)]
mod calibrate_rule_tests;
