//! The one rule for calibrating a light frame, used by every path that
//! calibrates one: the Darkroom build and accumulating masters, one-shot
//! integration, drizzle, Stack & Share and live calibration of a captured
//! frame.
//!
//! As PixInsight's ImageCalibration: in 32-bit float, the bias leaves the
//! light, the dark's thermal signal leaves it scaled to the light's exposure,
//! and the light is divided by the flat normalized to unit mean, then
//! cosmetic correction when asked. The float result is zero-based and never
//! clipped. A copy that cannot hold negative samples (the 16-bit copy, a
//! written frame) carries the frame's automatic output pedestal, WBPP's
//! default for lights. Which masters calibrate a light is chosen before this
//! (the Dart calibration selection); this rule applies them.

use crate::post_session::args::CalibrationArgs;
use crate::post_session::calibration_report::dark_is_of_light_exposure;
use crate::post_session::master_cards::fits_header_of;
use crate::post_session::masters::flat_pedestal_state;
use skotiq_imaging::calibration::{
    automatic_pedestal, calibrate_frame_f32, is_calibrated, stated_pedestal, without_pedestal,
    FlatPedestal, FloatCalibration,
};
use skotiq_imaging::calibration_masters::{cosmetic_correct_transient, CosmeticConfig};
use skotiq_imaging::stacking::debayer_cfa_to_rgb;
use skotiq_imaging::{read_image, ColorFilterArray, DebayerAlgorithm, FitsHeader, ImageData};
use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;

/// The HISTORY line of a master integrated from the zero-based float lights
/// this rule gives: no pedestal reaches it.
pub(crate) const FLOAT_CALIBRATION_HISTORY: &str =
    "Lights calibrated in 32-bit float; no pedestal in this master";

/// How a master build demosaics a color sensor's light once it is calibrated,
/// before it is registered: PixInsight's default (VNG) for a Bayer filter. An
/// X-Trans filter has its own method.
pub(crate) const LIGHT_DEMOSAIC: DebayerAlgorithm = DebayerAlgorithm::VNG;

/// A master flat and whether its bias pedestal is already removed.
pub(crate) struct FlatMaster {
    pub(crate) image: ImageData,
    pub(crate) pedestal: FlatPedestal,
}

/// The masters and options that calibrate a set of lights, read once.
#[derive(Default, Clone)]
pub struct LightCalibration {
    dark: Option<Arc<ImageData>>,
    /// The dark's exposure in seconds, when its header says.
    dark_exposure: Option<f64>,
    pub(crate) flat: Option<Arc<FlatMaster>>,
    bias: Option<Arc<ImageData>>,
    /// A dark that cannot be scaled to the light's exposure is an error.
    scale_dark: bool,
    cosmetic_correction: bool,
}

/// A light calibrated in floating point, and the 16-bit copy star detection
/// and registration run on.
pub struct CalibratedLight {
    /// `F32` and zero-based: sky that noise pulls below the dark is negative.
    pub image: ImageData,
    /// The automatic output pedestal in ADU, 0 when the frame needs none.
    /// It is in [`Self::sixteen_bit`] and [`Self::with_pedestal`], never in
    /// [`Self::image`].
    pub pedestal: f32,
    /// The samples plus the pedestal, rounded into 16 bits.
    pub sixteen_bit: ImageData,
    /// The multiplier applied to the dark's thermal signal.
    pub dark_scale: f64,
    /// The light's header said it was already calibrated, so no master was
    /// applied to it.
    pub already_calibrated: bool,
}

impl CalibratedLight {
    /// The `F32` frame a file carries: every sample plus the pedestal, which
    /// its `PEDESTAL` card states.
    pub fn with_pedestal(&self) -> ImageData {
        let image = &self.image;
        let data: Vec<f32> = image
            .samples_f64()
            .iter()
            .map(|v| (v + f64::from(self.pedestal)) as f32)
            .collect();
        ImageData::from_f32(image.width, image.height, image.channels, &data)
    }

    /// A zero-based `F32` frame with its automatic pedestal and 16-bit copy.
    pub(crate) fn new(image: ImageData, dark_scale: f64, already_calibrated: bool) -> Self {
        let pedestal = automatic_pedestal(&image.samples_f64()) as f32;
        let sixteen_bit = sixteen_bit_copy(&image, pedestal);
        Self {
            image,
            pedestal,
            sixteen_bit,
            dark_scale,
            already_calibrated,
        }
    }

    /// This calibrated mosaic demosaiced by `cfa` ([`LIGHT_DEMOSAIC`]), its
    /// pedestal and 16-bit copy taken from the color frame.
    pub(crate) fn demosaiced(self, cfa: &ColorFilterArray) -> Result<Self, String> {
        let image = debayer_cfa_to_rgb(&self.image, *cfa, LIGHT_DEMOSAIC)?;
        Ok(Self::new(image, self.dark_scale, self.already_calibrated))
    }
}

impl LightCalibration {
    /// Read the masters at these paths; an absent or empty path skips that
    /// correction.
    pub fn load(
        dark: &Option<String>,
        flat: &Option<String>,
        bias: &Option<String>,
    ) -> Result<Self, String> {
        Self::for_lights(&CalibrationArgs {
            dark: dark.clone(),
            flat: flat.clone(),
            bias: bias.clone(),
            ..CalibrationArgs::default()
        })
    }

    /// The calibration a request names.
    pub(crate) fn for_lights(calibration: &CalibrationArgs) -> Result<Self, String> {
        MasterCache::default().calibration(calibration)
    }

    /// No correction at all: no master and no cosmetic correction.
    pub fn is_empty(&self) -> bool {
        self.dark.is_none()
            && self.flat.is_none()
            && self.bias.is_none()
            && !self.cosmetic_correction
    }

    pub(crate) fn has_bias(&self) -> bool {
        self.bias.is_some()
    }

    pub(crate) fn has_dark(&self) -> bool {
        self.dark.is_some()
    }

    pub(crate) fn has_flat(&self) -> bool {
        self.flat.is_some()
    }

    /// Calibrate `light`, read with `header`. As PixInsight's ImageCalibration
    /// by default, the pedestal the header states leaves first. A light whose
    /// header says it is calibrated is not calibrated again. The exposure is
    /// `stated_exposure` when positive, else the header's (`EXPTIME`, else
    /// `EXPOSURE`); a dark of another exposure is scaled to it, which needs a
    /// master bias to tell the dark's thermal signal from its pedestal.
    pub fn apply(
        &self,
        light: &ImageData,
        header: &FitsHeader,
        stated_exposure: Option<f64>,
    ) -> Result<CalibratedLight, String> {
        let input_pedestal = stated_pedestal(header);
        if is_calibrated(header) {
            let data: Vec<f32> = light
                .samples_f64()
                .iter()
                .map(|v| (v - input_pedestal) as f32)
                .collect();
            let image = ImageData::from_f32(light.width, light.height, light.channels, &data);
            return Ok(CalibratedLight::new(image, 1.0, true));
        }
        let exposure = light_exposure(stated_exposure, header);
        let dark_scale = self.dark_scale(exposure)?;
        if self.scale_dark
            && self.dark.is_some()
            && (self.bias.is_none() || self.dark_exposure.is_none() || exposure.is_none())
        {
            return Err(
                "the dark is to be scaled, but scaling needs a master bias and the exposures of the dark and the light".to_string(),
            );
        }
        let cal = FloatCalibration {
            bias: self.bias.as_deref(),
            dark: self.dark.as_deref(),
            dark_scale,
            flat: self.flat.as_deref().map(|f| &f.image),
            flat_pedestal: self
                .flat
                .as_deref()
                .map_or(FlatPedestal::Removed, |f| f.pedestal),
            cfa: skotiq_imaging::read_color_filter_array(header),
        };
        let light = without_pedestal(light.clone(), input_pedestal);
        let mut image =
            calibrate_frame_f32(&light, &cal).map_err(|e| format!("calibration failed: {e}"))?;
        if self.cosmetic_correction {
            cosmetic_correct_transient(&mut image, CosmeticConfig::default())
                .map_err(|e| format!("cosmetic correction failed: {e}"))?;
        }
        Ok(CalibratedLight::new(image, dark_scale, false))
    }

    /// The dark multiplier for a light of `light_exposure` seconds: the
    /// exposure ratio when the dark is of another exposure, otherwise 1.
    fn dark_scale(&self, light_exposure: Option<f64>) -> Result<f64, String> {
        let (Some(_), Some(dark_s), Some(light_s)) =
            (&self.dark, self.dark_exposure, light_exposure)
        else {
            return Ok(1.0);
        };
        if dark_s <= 0.0 || light_s <= 0.0 || dark_is_of_light_exposure(light_s, dark_s) {
            return Ok(1.0);
        }
        if self.bias.is_none() {
            return Err(format!(
                "the dark is {dark_s} s and the light {light_s} s; a dark of another exposure can only be scaled with a master bias"
            ));
        }
        Ok(light_s / dark_s)
    }
}

/// A light's exposure: the one the caller states when positive, else the
/// one its header states.
fn light_exposure(stated: Option<f64>, header: &FitsHeader) -> Option<f64> {
    stated
        .filter(|s| *s > 0.0)
        .or_else(|| skotiq_imaging::acquisition(header).exposure_s)
}

/// The calibrated samples plus `pedestal`, rounded into 16 bits.
pub(crate) fn sixteen_bit_copy(image: &ImageData, pedestal: f32) -> ImageData {
    sixteen_bit_levels(
        &image.samples_f64(),
        (image.width, image.height, image.channels),
        pedestal,
    )
}

/// Channel-interleaved `samples` of a `(width, height, channels)` frame plus
/// `pedestal`, rounded into 16 bits; a sample that is not finite becomes 0.
pub(crate) fn sixteen_bit_levels(
    samples: &[f64],
    (width, height, channels): (u32, u32, u32),
    pedestal: f32,
) -> ImageData {
    let pedestal = f64::from(pedestal);
    let data: Vec<u16> = samples
        .iter()
        .map(|v| {
            if v.is_finite() {
                (v + pedestal).round().clamp(0.0, 65535.0) as u16
            } else {
                0
            }
        })
        .collect();
    ImageData::from_u16(width, height, channels, &data)
}

/// Calibration masters read once and shared by every group that names them.
#[derive(Default)]
pub(crate) struct MasterCache {
    images: HashMap<String, Arc<ImageData>>,
    flats: HashMap<String, Arc<FlatMaster>>,
}

fn present(path: &Option<String>) -> Option<&str> {
    path.as_deref().map(str::trim).filter(|p| !p.is_empty())
}

impl MasterCache {
    fn image(
        &mut self,
        path: &Option<String>,
        label: &str,
    ) -> Result<Option<Arc<ImageData>>, String> {
        let Some(path) = present(path) else {
            return Ok(None);
        };
        if let Some(image) = self.images.get(path) {
            return Ok(Some(Arc::clone(image)));
        }
        let read = read_image(Path::new(path))
            .map_err(|e| format!("failed to read {label} master '{path}': {e}"))?;
        let image = Arc::new(without_pedestal(read.image, stated_pedestal(&read.header)));
        self.images.insert(path.to_string(), Arc::clone(&image));
        Ok(Some(image))
    }

    /// The master flat at `path` with what its header says about its
    /// pedestal, so a bias-corrected master is not bias-subtracted again.
    pub(crate) fn flat(
        &mut self,
        path: &Option<String>,
    ) -> Result<Option<Arc<FlatMaster>>, String> {
        let Some(key) = present(path) else {
            return Ok(None);
        };
        if let Some(flat) = self.flats.get(key) {
            return Ok(Some(Arc::clone(flat)));
        }
        let read = read_image(Path::new(key))
            .map_err(|e| format!("failed to read flat master '{key}': {e}"))?;
        let image = without_pedestal(read.image, stated_pedestal(&read.header));
        let flat = Arc::new(FlatMaster {
            pedestal: flat_pedestal_state(&image, Some(&read.header)),
            image,
        });
        self.flats.insert(key.to_string(), Arc::clone(&flat));
        Ok(Some(flat))
    }

    pub(crate) fn calibration(
        &mut self,
        calibration: &CalibrationArgs,
    ) -> Result<LightCalibration, String> {
        Ok(LightCalibration {
            dark: self.image(&calibration.dark, "dark")?,
            dark_exposure: present(&calibration.dark)
                .and_then(fits_header_of)
                .and_then(|h| skotiq_imaging::acquisition(&h).exposure_s),
            flat: self.flat(&calibration.flat)?,
            bias: self.image(&calibration.bias, "bias")?,
            scale_dark: calibration.scale_dark,
            cosmetic_correction: calibration.cosmetic_correction,
        })
    }
}

#[cfg(test)]
mod mosaic_flat_tests {
    use super::*;
    use skotiq_imaging::write_fits;

    /// A one-shot-color light is divided by its mosaic flat scaled per filter
    /// color, from the light's own BAYERPAT, as PixInsight's ImageCalibration
    /// does with separate CFA flat scaling factors.
    #[test]
    fn a_color_light_takes_its_flat_per_filter_color() {
        let dir = tempfile::tempdir().unwrap();
        let size = 4usize;
        // RGGB: red at even x and y, blue at odd x and y.
        let level = |i: usize| match (i % size % 2, i / size % 2) {
            (0, 0) => 20_000.0,
            (1, 1) => 30_000.0,
            _ => 40_000.0,
        };
        let flat: Vec<f32> = (0..size * size).map(level).collect();
        let mut flat_header = FitsHeader::new();
        flat_header.set_string("IMAGETYP", "MASTER_FLAT");
        let flat_path = dir.path().join("flat.fits");
        write_fits(
            &flat_path,
            &ImageData::from_f32(size as u32, size as u32, 1, &flat),
            &flat_header,
        )
        .unwrap();
        let calibration = LightCalibration::for_lights(&CalibrationArgs {
            flat: Some(flat_path.to_string_lossy().to_string()),
            ..CalibrationArgs::default()
        })
        .unwrap();

        let light = ImageData::from_u16(size as u32, size as u32, 1, &vec![10_000; size * size]);
        let mut header = FitsHeader::new();
        header.set_string("BAYERPAT", "RGGB");
        let calibrated = calibration.apply(&light, &header, None).unwrap();

        let samples = calibrated.image.samples_f64();
        assert!(
            samples.iter().all(|v| (v - samples[0]).abs() < 1e-3),
            "{samples:?}"
        );
    }
}
