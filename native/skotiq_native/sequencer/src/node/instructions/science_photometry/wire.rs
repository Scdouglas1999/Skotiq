use crate::Binning;
use serde::{Deserialize, Serialize};

/// Configuration for the
/// [`NodeType::SciencePhotometry`](crate::NodeType::SciencePhotometry)
/// instruction.
///
/// Differential photometry workflow: the user picks a target (variable
/// star, exoplanet host, etc.) and one or more reference stars in the same
/// field, points the rig, and lets a long burst run at constant cadence.
/// Each frame yields one `photometry_measurements` row containing the
/// instrumental magnitude of the target + (when `apply_differential` is
/// true) the differential magnitude against the average reference star
/// flux.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SciencePhotometryConfig {
    /// Target object identifier in the catalogue used by the science
    /// pipeline (e.g. `"V0376 Per"`, `"KIC-9832227"`, `"TIC-25155310"`).
    /// Surfaced as the FITS `OBJCAT` keyword.
    pub target_designation: String,
    /// Reference stars (catalogue IDs) used for differential photometry.
    /// Empty when `apply_differential` is false. Surfaced as the FITS
    /// `REFSTARS` keyword (comma-separated).
    #[serde(default)]
    pub reference_stars: Vec<String>,
    /// Maximum gap (seconds) allowed between consecutive exposure starts.
    /// If exceeded — usually due to a mid-burst autofocus or dither — the
    /// node emits a `ProgressDetail::PhotometryCadenceBroken` warning.
    /// 0.0 disables cadence checking; values below `exposure_secs` are
    /// physically impossible and rejected by the validator.
    #[serde(default = "default_photometry_cadence_gap")]
    pub max_cadence_gap_secs: f64,
    /// Photometric filter (one of `V`, `B`, `R`, `I`, `g`, `r`, `i`, `z`,
    /// `Clear`, `CV`). Non-photometric filters are flagged by the
    /// validator.
    pub filter: String,
    /// Per-frame exposure duration in seconds. Constant cadence requires
    /// this to be uniform across the burst.
    pub exposure_secs: f64,
    /// Number of frames to capture in the burst.
    pub count: u32,
    /// When true, the science pipeline extracts the target's instrumental
    /// magnitude from each captured frame in real time and writes a row
    /// to `photometry_measurements`. When false the frames are captured
    /// "raw" and the science pipeline does the extraction offline.
    #[serde(default = "default_photometry_reduce_live")]
    pub reduce_live: bool,
    /// When true (and `reduce_live` is true), the runtime additionally
    /// computes the differential magnitude against `reference_stars` and
    /// stamps `DIFFMAG` into the FITS header. Requires non-empty
    /// `reference_stars`.
    #[serde(default = "default_photometry_apply_differential")]
    pub apply_differential: bool,
    /// Per-frame quality gates. Frames that fail are rejected via the
    /// Image Grading reject path; the photometry row is still
    /// written (with `is_outlier = true`) so the offline pipeline has
    /// the full chronological record.
    #[serde(default)]
    pub quality: PhotometryQualityGates,
    /// Optional gain override. None falls back to the camera's profile
    /// default; matches `ExposureConfig::gain`.
    #[serde(default)]
    pub gain: Option<i32>,
    /// Optional offset override.
    #[serde(default)]
    pub offset: Option<i32>,
    /// Binning. Photometry typically wants 1x1 to preserve PSF sampling;
    /// the validator warns when binning != 1x1 for photometric filters.
    #[serde(default)]
    pub binning: Binning,
}

fn default_photometry_cadence_gap() -> f64 {
    2.0
}

fn default_photometry_reduce_live() -> bool {
    true
}

fn default_photometry_apply_differential() -> bool {
    true
}

impl Default for SciencePhotometryConfig {
    fn default() -> Self {
        Self {
            target_designation: String::new(),
            reference_stars: Vec::new(),
            max_cadence_gap_secs: default_photometry_cadence_gap(),
            filter: "Clear".to_string(),
            exposure_secs: 60.0,
            count: 60,
            reduce_live: default_photometry_reduce_live(),
            apply_differential: default_photometry_apply_differential(),
            quality: PhotometryQualityGates::default(),
            gain: None,
            offset: None,
            binning: Binning::One,
        }
    }
}

impl SciencePhotometryConfig {
    /// True when the configured `filter` is one of the standard
    /// photometric bands. Used by validation and by the FITS header
    /// writer to gate the `INSTRMAG`/`DIFFMAG` keywords: photometric
    /// magnitudes are never stamped on frames captured through a
    /// non-photometric filter.
    pub fn is_photometric_filter(&self) -> bool {
        Self::is_photometric_filter_name(&self.filter)
    }

    /// Static check usable in validation without constructing a config.
    pub fn is_photometric_filter_name(name: &str) -> bool {
        PHOTOMETRIC_FILTER_BANDS.contains(&name.trim())
    }
}

/// The photometric filter names a photometry step accepts: Johnson-Cousins
/// (U, B, V, R, I), Sloan/SDSS (g, r, i, z, primed or not), Clear, and the
/// AAVSO unfiltered labels (CV, CR, CB: clear reduced to V, R or B). The app's
/// list is held to this one by `test_fixtures/wire_words/photometric_bands.json`.
pub const PHOTOMETRIC_FILTER_BANDS: [&str; 17] = [
    "V", "B", "R", "I", "U", "g", "r", "i", "z", "g'", "r'", "i'", "z'", "Clear", "CV", "CR", "CB",
];

#[cfg(test)]
mod photometric_bands_fixture_tests {
    const FIXTURE: &str = "wire_words/photometric_bands.json";

    /// Regenerate with `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_sequencer
    /// photometric_bands_fixture`.
    #[test]
    fn photometric_bands_fixture() {
        let value = serde_json::json!(super::PHOTOMETRIC_FILTER_BANDS);
        skotiq_wire_fixtures::pin_json(
            FIXTURE,
            &value,
            "the photometric bands changed; regenerate the fixture and update the app",
        );
    }
}

/// Where a Science Photometry node's burst stands: kept while it runs and
/// after a stop cuts it short, saved in the run's checkpoint so a resumed run
/// continues it.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PhotometryCheckpoint {
    /// Unix epoch seconds at which the previous frame started exposing.
    /// `None` before the first frame of the burst.
    pub last_frame_start_unix_secs: Option<f64>,
    /// Frames of the burst taken so far, accepted or rejected.
    pub frames_captured: u32,
    /// Cadence-broken warnings the burst emitted.
    pub cadence_breaks: u32,
}

/// Per-frame quality gates for photometric capture.
///
/// All thresholds are honoured by the runtime when
/// `SciencePhotometryConfig::reduce_live` is true. A frame failing any
/// gate is routed to the Image Grading reject folder and its
/// `photometry_measurements` row is marked `is_outlier = true` (so the
/// offline pipeline can still re-analyse the data if desired).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PhotometryQualityGates {
    /// Minimum target SNR to accept. AAVSO publishes per-band SNR
    /// thresholds (V: 50, B: 30, etc.); the default here matches the
    /// "research-grade transit" threshold from the AAVSO Observer
    /// Manual.
    #[serde(default = "default_photometry_min_snr")]
    pub min_snr: f64,
    /// Maximum acceptable FWHM in arcseconds. Frames blurrier than this
    /// are usually wind-affected or out-of-focus; rejecting them
    /// preserves the light curve's noise floor.
    #[serde(default = "default_photometry_max_fwhm_arcsec")]
    pub max_fwhm_arcsec: f64,
    /// When true, frames where ANY reference star failed to extract are
    /// rejected (differential magnitude is unreliable). When false,
    /// missing references are tolerated and the runtime falls back to
    /// per-frame instrumental magnitude.
    #[serde(default = "default_photometry_require_all_refs_visible")]
    pub require_all_refs_visible: bool,
    /// Maximum airmass. Frames captured too close to the horizon suffer
    /// large extinction errors; default 2.5 (~24° altitude) matches the
    /// AAVSO Bright Star Monitor cut-off.
    #[serde(default = "default_photometry_max_airmass")]
    pub max_airmass: f64,
}

fn default_photometry_min_snr() -> f64 {
    50.0
}

fn default_photometry_max_fwhm_arcsec() -> f64 {
    5.0
}

fn default_photometry_require_all_refs_visible() -> bool {
    true
}

fn default_photometry_max_airmass() -> f64 {
    2.5
}

impl Default for PhotometryQualityGates {
    fn default() -> Self {
        Self {
            min_snr: default_photometry_min_snr(),
            max_fwhm_arcsec: default_photometry_max_fwhm_arcsec(),
            require_all_refs_visible: default_photometry_require_all_refs_visible(),
            max_airmass: default_photometry_max_airmass(),
        }
    }
}

/// One outcome of evaluating [`PhotometryQualityGates`] against a frame.
///
/// `Pass` means every gate passed; `Reject` carries the failure reason so
/// the Image Grading reject path can stamp it into the
/// `FrameRejected` progress event.
#[derive(Debug, Clone, PartialEq)]
pub enum PhotometryFrameVerdict {
    Pass,
    Reject { reason: String },
}

impl PhotometryQualityGates {
    /// Apply the gates to a measured frame. `snr`, `fwhm_arcsec`,
    /// `airmass`, and `refs_visible` are all `Option` because the
    /// extractor may not have produced the corresponding measurement
    /// (e.g. no plate-solve => no airmass). A missing measurement is a
    /// Reject when the corresponding gate is active, never a silent pass.
    pub fn evaluate(
        &self,
        snr: Option<f64>,
        fwhm_arcsec: Option<f64>,
        airmass: Option<f64>,
        refs_total: usize,
        refs_visible: usize,
    ) -> PhotometryFrameVerdict {
        if self.min_snr > 0.0 {
            let measured = match snr {
                Some(v) => v,
                None => {
                    return PhotometryFrameVerdict::Reject {
                        reason: "SNR not measured (no stars detected?)".to_string(),
                    };
                }
            };
            if measured < self.min_snr {
                return PhotometryFrameVerdict::Reject {
                    reason: format!("SNR {:.1} below threshold {:.1}", measured, self.min_snr),
                };
            }
        }
        if self.max_fwhm_arcsec > 0.0 {
            let measured = match fwhm_arcsec {
                Some(v) => v,
                None => {
                    return PhotometryFrameVerdict::Reject {
                        reason: "FWHM not measured (no stars detected?)".to_string(),
                    };
                }
            };
            if measured > self.max_fwhm_arcsec {
                return PhotometryFrameVerdict::Reject {
                    reason: format!(
                        "FWHM {:.2}\" above threshold {:.2}\"",
                        measured, self.max_fwhm_arcsec
                    ),
                };
            }
        }
        if self.max_airmass > 0.0 {
            let measured = match airmass {
                Some(v) => v,
                None => {
                    return PhotometryFrameVerdict::Reject {
                        reason: "Airmass not computed (no altitude?)".to_string(),
                    };
                }
            };
            if measured > self.max_airmass {
                return PhotometryFrameVerdict::Reject {
                    reason: format!(
                        "Airmass {:.2} above threshold {:.2}",
                        measured, self.max_airmass
                    ),
                };
            }
        }
        if self.require_all_refs_visible && refs_total > 0 && refs_visible < refs_total {
            return PhotometryFrameVerdict::Reject {
                reason: format!(
                    "Only {}/{} reference stars visible",
                    refs_visible, refs_total
                ),
            };
        }
        PhotometryFrameVerdict::Pass
    }
}
