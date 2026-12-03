use std::borrow::Cow;
use std::collections::BTreeMap;

use skotiq_imaging::stacking::FrameTelemetry;
use skotiq_imaging::temporal_flats::{TemporalFlatPose, TemporalFlats};
use skotiq_imaging::{read_image, ColorFilterArray, ImageData};

#[derive(Default)]
pub(crate) struct LiveTemporalFlats {
    // A combined slot can receive independently matched masters for several filters.
    models: BTreeMap<(String, bool), TemporalFlats>,
    dark: Option<(String, ImageData)>,
}

impl LiveTemporalFlats {
    /// A matched master dark already contains the camera bias. Remove it once,
    /// in linear ADU before flat division, keeping negative samples as F32.
    pub(crate) fn subtract_dark(&mut self, raw: ImageData, path: Option<&str>) -> ImageData {
        let Some(path) = path else {
            return raw;
        };
        if self.dark.as_ref().is_none_or(|(old, _)| old != path) {
            match read_image(std::path::Path::new(path)) {
                Ok(master) => {
                    let pedestal = skotiq_imaging::calibration::stated_pedestal(&master.header);
                    let image =
                        skotiq_imaging::calibration::without_pedestal(master.image, pedestal);
                    self.dark = Some((path.to_owned(), image));
                }
                Err(error) => {
                    tracing::warn!(%path, %error, "Temporal Flats master dark unavailable");
                    return raw;
                }
            }
        }
        let calibration = skotiq_imaging::calibration::FloatCalibration {
            dark: self.dark.as_ref().map(|(_, image)| image),
            ..Default::default()
        };
        skotiq_imaging::calibration::calibrate_frame_f32(&raw, &calibration).unwrap_or_else(
            |error| {
                tracing::warn!(%path, %error, "Temporal Flats skipped incompatible master dark");
                raw
            },
        )
    }

    pub(crate) fn frame<'a>(
        &mut self,
        raw: &'a ImageData,
        reference: Option<&str>,
        cfa: Option<ColorFilterArray>,
        calibrated: bool,
    ) -> (Cow<'a, ImageData>, Option<&mut TemporalFlats>) {
        let mut learning = None;
        let mut image = Cow::Borrowed(raw);
        if let Some(path) = reference {
            let key = (path.to_owned(), calibrated);
            if !self.models.contains_key(&key) {
                match read_image(std::path::Path::new(path))
                    .map_err(|e| e.to_string())
                    .and_then(|flat| TemporalFlats::from_reference(&flat.image, cfa))
                {
                    Ok(model) => {
                        self.models.insert(key.clone(), model);
                    }
                    Err(error) => {
                        tracing::warn!(%path, %error, "Temporal Flats reference unavailable")
                    }
                }
            }
            if let Some(model) = self.models.get_mut(&key) {
                let corrected = if calibrated {
                    model.apply_residual(raw)
                } else {
                    model.apply(raw)
                };
                match corrected {
                    Ok(corrected) => {
                        image = Cow::Owned(corrected);
                        learning = Some(model);
                    }
                    Err(error) => {
                        tracing::warn!(%path, %error, "Temporal Flats skipped an incompatible light")
                    }
                }
            }
        }
        (image, learning)
    }
}

pub(crate) fn observe(
    model: Option<&mut TemporalFlats>,
    raw: &ImageData,
    telemetry: &FrameTelemetry,
    output_width: u32,
    calibrated: bool,
) {
    let Some(model) = model else {
        return;
    };
    // Superpixel centroids are measured on the downsampled grid. Convert both
    // shifts and the rotation origin to native detector pixel centers.
    let scale = if raw.width > output_width {
        (raw.width / output_width) as f64
    } else {
        1.0
    };
    let center = (scale - 1.0) * 0.5;
    let (sin, cos) = telemetry.rotation_deg.to_radians().sin_cos();
    let pose = TemporalFlatPose {
        shift_x_px: scale * telemetry.shift_x_px + center * (1.0 - cos + sin),
        shift_y_px: scale * telemetry.shift_y_px + center * (1.0 - cos - sin),
        rotation_deg: telemetry.rotation_deg,
    };
    let result = if calibrated {
        model.observe_calibrated(raw, pose)
    } else {
        model.observe(raw, pose)
    };
    if let Err(error) = result {
        tracing::warn!(%error, "Temporal Flats skipped an accepted light while learning");
    }
}
