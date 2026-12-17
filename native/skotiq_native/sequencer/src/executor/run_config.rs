//! The operator's settings for runs, and the one path that changes them.
//!
//! [`RunConfig`] is every setting the app pushes. [`RunConfigStore`] holds the
//! current value for the executor, the run's tasks and the trigger-run
//! instructions, and [`RunConfigStore::apply`] is the only way it changes:
//! diff against the current value, store, carry each changed section to the
//! places that keep a copy derived from it, and announce each changed section
//! once. An idle executor and a running one take the same path.
//!
//! Not settings, and not here: what one start consumes ([`RunStaging`]), what
//! is read from the loaded sequence (the trigger autofocus tuning of its first
//! Autofocus node, kept beside the config because the operator's tuning takes
//! precedence over it), the live sky readings the app feeds in ([`SkyFeed`]),
//! and the defect map, which the host loads from a file and hands over whole.

use super::{ExecutorEvent, ObserverProfile, ParkPolicy, RunCell};
use crate::instructions::{DeviceRetryHandle, DeviceRetryPolicy};
use crate::node::context::{CloudMotionSnapshot, TransparencyBackupPlan};
use crate::scheduling::{
    AdaptiveExposureConfig, BudgetRegistry, BudgetRegistrySnapshot, ConditionsScore,
};
use crate::triggers::{TriggerManager, TriggerState};
use crate::{AutofocusConfig, GuiderSettle, MeridianFlipConfig, SafetyFailMode, TriggerType};
use parking_lot::RwLock as StdRwLock;
use serde::{Deserialize, Serialize};
use skotiq_imaging::{
    frame_extension, ChecksumAlgorithm, FrameWriteOptions, ImageFormat, XisfCompression,
    XisfWriteOptions,
};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tokio::sync::RwLock;

/// Every operator setting a run reads. A field the app has not pushed keeps
/// its default, so a partial value (or one written by an older app) loads.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct RunConfig {
    /// Dither size and settle for trigger-driven dithers and Dither nodes
    /// that carry no values of their own.
    pub dither: crate::DitherConfig,
    /// The operator's autofocus tuning for trigger-fired refocus. `None`
    /// leaves it to the sequence's first Autofocus node, then to library
    /// defaults; see [`RunConfigStore::trigger_autofocus`].
    pub autofocus: Option<AutofocusConfig>,
    /// Frames between the standard autofocus-interval trigger's refocus runs;
    /// 0 turns the frame cadence off. `None` keeps the trigger's own value.
    pub autofocus_interval_frames: Option<u32>,
    /// Minutes between the same trigger's refocus runs, whichever cadence
    /// comes first; 0 turns the time cadence off. `None` keeps the trigger's
    /// own value.
    pub autofocus_interval_minutes: Option<u32>,
    /// How high a target must stand at the site, by azimuth: the property
    /// horizon when the operator set one, otherwise the minimum altitude.
    /// `None` means the app has not sent one; nothing is then held to a
    /// floor.
    pub altitude_floor: Option<crate::scheduling::AltitudeFloor>,
    /// Highest Sun altitude at which a light frame may be taken. Read it
    /// through [`RunConfig::max_sun_altitude`], which resolves the default.
    pub max_sun_altitude_degrees: Option<f64>,
    /// Filter name -> focus offset in steps, measured from
    /// [`Self::filter_focus_reference`].
    pub filter_focus_offsets: HashMap<String, i32>,
    /// The filter the offsets are measured from. It has offset 0 even with
    /// no row. A filter with no row is not this filter.
    #[serde(default)]
    pub filter_focus_reference: Option<String>,
    /// What missing safety data means.
    pub safety_fail_mode: SafetyFailMode,
    /// Cadence of safety and humidity device polls. `0` is the default
    /// cadence.
    pub safety_check_interval_secs: u64,
    /// How long an unsafe verdict from the app may go without a refresh
    /// before it counts as stale. `0` is the default window.
    pub weather_verdict_staleness_secs: u64,
    /// How long the sky must read safe before a weather hold ends. `None` is
    /// [`super::DEFAULT_WEATHER_RESUME_AFTER_SAFE_SECS`].
    pub weather_resume_after_safe_secs: Option<u64>,
    /// Grading thresholds for exposures without their own. `None` turns
    /// grading off for them.
    pub default_quality_check: Option<crate::quality::ImageQualityCheck>,
    /// Where rejected frames go. `None` is a `Reject/` folder beside the
    /// frames.
    pub reject_folder_path: Option<String>,
    /// Observer and equipment names for the FITS header.
    pub observer_profile: ObserverProfile,
    /// Retry cadence and budget of the recovery ladder, and what a run that
    /// gives up may do to the rig.
    pub recovery: crate::recovery::RecoveryRuntimeConfig,
    /// Sky-brightness adaptive exposure for exposures without their own.
    pub default_adaptive_exposure: Option<AdaptiveExposureConfig>,
    /// Whether the standard weather and dawn triggers may park.
    pub park_policy: ParkPolicy,
    /// Camera and filter-wheel retries.
    pub device_retry: DeviceRetryPolicy,
    /// The operator's meridian-flip settings for the standard flip trigger.
    /// `None` leaves the trigger as it is.
    pub meridian_flip: Option<MeridianFlipConfig>,
    /// Whether a quality problem the software judges stops the run. Off by
    /// default: only a risk to the hardware stops a run by itself.
    pub stop_on_quality_problems: bool,
    /// Whether decisions are written to the replay log.
    pub decision_logging_enabled: bool,
    /// What is saved for a frame from a camera that delivers its own file.
    pub camera_file_saving: CameraFileSaving,
    /// The file format captured frames are written in.
    pub frame_format: FrameFormat,
    /// How far, in °C, a dark's sensor temperature may be from a light's and
    /// still calibrate it: the dark library's tolerance. A dark, bias or dark
    /// flat is taken only with the sensor this close to the cooler's
    /// set-point. `None` holds them to the set-point's read jitter.
    pub calibration_temperature_tolerance_c: Option<f64>,
    /// How close to the target, in arcseconds, every centering of the run
    /// counts as centered: the Center step, the recenters of the frame watch
    /// and the drift trigger, and the recenter after a mount fault.
    pub centering_tolerance_arcsec: f64,
    /// A centering whose solves stop closing in accepts the pointing when it
    /// is within this many times [`Self::centering_tolerance_arcsec`], with a
    /// note. A drifting unguided mount moves farther between a solve and its
    /// correction than the tolerance, so it never lands inside it. 1 (or
    /// less) is off: only the tolerance centers.
    pub centering_close_enough_multiple: f64,
    /// Whether a plate solve may search the whole sky: after its searches
    /// around a known position fail, or when no position is known. Off, every
    /// solve searches only around a position.
    pub allow_blind_solve: bool,
    /// The frame watch's drift limit, obstruction detection and the
    /// obstructions learned at the run's site. `None` until the app sends
    /// them; see [`RunConfigStore::frame_watch`].
    pub frame_watch: Option<crate::frame_watch::FrameWatchConfig>,
    /// Temperature compensation between light frames. `None` until the app
    /// sends it; see [`RunConfigStore::compensation_between_frames`].
    pub temperature_compensation:
        Option<crate::temperature_compensation::BetweenFramesCompensation>,
    /// When the last polar alignment the app recorded finished, on any
    /// equipment profile; `None` when it has recorded none. The guide
    /// insights say whether one was run tonight.
    pub last_polar_alignment: Option<chrono::DateTime<chrono::Utc>>,
}

/// The centering tolerance of a fresh install, in arcseconds.
pub const DEFAULT_CENTERING_TOLERANCE_ARCSEC: f64 = 5.0;

/// Off: a centering ends only inside the tolerance.
pub const DEFAULT_CENTERING_CLOSE_ENOUGH_MULTIPLE: f64 = 1.0;

/// What is saved for a frame from a camera that delivers its own file (a
/// DSLR's or mirrorless body's raw file). A camera that delivers none (every
/// astronomy camera) always gets the converted file.
///
/// Named on the wire as the app's setting stores it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub enum CameraFileSaving {
    /// The app's own file (FITS or XISF).
    #[default]
    #[serde(rename = "converted")]
    Converted,
    /// The camera's file exactly as delivered, and nothing else.
    #[serde(rename = "camera")]
    CameraFile,
    /// Both, side by side under one name.
    #[serde(rename = "both")]
    Both,
}

impl CameraFileSaving {
    pub fn writes_converted(self) -> bool {
        self != Self::CameraFile
    }

    pub fn writes_camera_file(self) -> bool {
        self != Self::Converted
    }
}

/// The archive format a captured frame is written in, by a run and by a
/// manual capture alike.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct FrameFormat {
    pub format: ArchiveFormat,
    /// Named as the XISF `compression` attribute names it (`zstd+sh`, `lz4`),
    /// `none` for none.
    #[serde(with = "xisf_compression_name")]
    pub xisf_compression: Option<XisfCompression>,
    /// Write an SHA-1 checksum for each XISF data block.
    pub xisf_checksums: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub enum ArchiveFormat {
    #[default]
    #[serde(rename = "FITS")]
    Fits,
    #[serde(rename = "XISF")]
    Xisf,
}

impl FrameFormat {
    pub fn image_format(&self) -> ImageFormat {
        match self.format {
            ArchiveFormat::Fits => ImageFormat::Fits,
            ArchiveFormat::Xisf => ImageFormat::Xisf,
        }
    }

    /// The extension, without the dot, a frame is saved under.
    pub fn extension(&self) -> &'static str {
        frame_extension(self.image_format())
    }

    pub fn write_options(&self) -> FrameWriteOptions {
        FrameWriteOptions {
            xisf: XisfWriteOptions {
                compression: self.xisf_compression,
                checksum: self.xisf_checksums.then_some(ChecksumAlgorithm::Sha1),
                thumbnail: true,
            },
        }
    }
}

mod xisf_compression_name {
    use serde::{Deserialize, Deserializer, Serializer};
    use skotiq_imaging::XisfCompression;

    pub fn serialize<S: Serializer>(
        value: &Option<XisfCompression>,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        match value {
            None => serializer.serialize_str("none"),
            Some(compression) => serializer.serialize_str(&format!(
                "{}{}",
                compression.codec.name(),
                if compression.shuffle { "+sh" } else { "" }
            )),
        }
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(
        deserializer: D,
    ) -> Result<Option<XisfCompression>, D::Error> {
        let name = String::deserialize(deserializer)?;
        XisfCompression::from_name(&name).map_err(serde::de::Error::custom)
    }
}

impl Default for RunConfig {
    fn default() -> Self {
        Self {
            dither: crate::DitherConfig::default(),
            autofocus: None,
            autofocus_interval_frames: None,
            autofocus_interval_minutes: None,
            altitude_floor: None,
            max_sun_altitude_degrees: None,
            filter_focus_offsets: HashMap::new(),
            filter_focus_reference: None,
            safety_fail_mode: SafetyFailMode::default(),
            safety_check_interval_secs: 0,
            weather_verdict_staleness_secs: 0,
            weather_resume_after_safe_secs: None,
            default_quality_check: None,
            reject_folder_path: None,
            observer_profile: ObserverProfile::default(),
            recovery: crate::recovery::RecoveryRuntimeConfig::default(),
            default_adaptive_exposure: None,
            park_policy: ParkPolicy::default(),
            device_retry: DeviceRetryPolicy::default(),
            meridian_flip: None,
            stop_on_quality_problems: false,
            decision_logging_enabled: true,
            camera_file_saving: CameraFileSaving::default(),
            frame_format: FrameFormat::default(),
            calibration_temperature_tolerance_c: None,
            centering_tolerance_arcsec: DEFAULT_CENTERING_TOLERANCE_ARCSEC,
            centering_close_enough_multiple: DEFAULT_CENTERING_CLOSE_ENOUGH_MULTIPLE,
            allow_blind_solve: true,
            frame_watch: None,
            temperature_compensation: None,
            last_polar_alignment: None,
        }
    }
}

impl RunConfig {
    /// The dither a run takes: the operator's dither settings once the app
    /// has pushed them (non-zero pixels), with the pattern and grid size of
    /// `step`, which those settings do not carry; `step` itself before then.
    /// The Dither Interval trigger and a Smart Exposure's own dithers both
    /// take it, read as each dither starts.
    pub fn dither_for(&self, step: &crate::DitherConfig) -> crate::DitherConfig {
        if self.dither.pixels > 0.0 {
            crate::DitherConfig {
                pixels: self.dither.pixels,
                settle_pixels: self.dither.settle_pixels,
                settle_time: self.dither.settle_time,
                settle_timeout: self.dither.settle_timeout,
                ra_only: self.dither.ra_only,
                pattern: step.pattern,
                grid_size: step.grid_size,
            }
        } else {
            step.clone()
        }
    }

    /// The daylight gate's limit: the pushed value, or nautical darkness
    /// when nothing usable was pushed, so the native gate is never weaker
    /// than the app's gate it backstops.
    pub fn max_sun_altitude(&self) -> f64 {
        match self.max_sun_altitude_degrees {
            Some(degrees) if degrees.is_finite() => degrees,
            _ => crate::instructions::DEFAULT_MAX_SUN_ALTITUDE_DEGREES,
        }
    }

    /// Why the operator's settings cannot be run with, or `Ok` when they
    /// can. Each rule refuses a value that would silently turn a protection
    /// off or make a run refuse to retry.
    pub fn validate(&self) -> Result<(), String> {
        let mut problems = Vec::new();
        if self.safety_check_interval_secs != 0
            && !(5..=3600).contains(&self.safety_check_interval_secs)
        {
            problems.push(format!(
                "the safety check interval must be 5 to 3600 seconds (was {})",
                self.safety_check_interval_secs
            ));
        }
        if let Some(flip) = &self.meridian_flip {
            if flip.max_retries > 0 && flip.retry_delays_secs.is_empty() {
                problems.push(
                    "the meridian flip allows retries but gives no retry delays, so it would \
                     refuse to retry"
                        .to_string(),
                );
            }
        }
        let max = crate::instructions::MAX_DEVICE_RETRIES;
        if self.device_retry.camera_retries > max || self.device_retry.filter_wheel_retries > max {
            problems.push(format!(
                "retry counts must be 0 to {max} (camera {}, filter wheel {})",
                self.device_retry.camera_retries, self.device_retry.filter_wheel_retries
            ));
        }
        if self.recovery.retry_interval_secs.is_nan() || self.recovery.retry_interval_secs <= 0.0 {
            problems.push(format!(
                "the recovery retry interval must be more than 0 s (was {})",
                self.recovery.retry_interval_secs
            ));
        }
        if self.recovery.max_duration_secs.is_nan() || self.recovery.max_duration_secs <= 0.0 {
            problems.push(format!(
                "the recovery duration must be more than 0 s (was {})",
                self.recovery.max_duration_secs
            ));
        }
        if !self.centering_tolerance_arcsec.is_finite() || self.centering_tolerance_arcsec <= 0.0 {
            problems.push(format!(
                "the centering tolerance must be more than 0 arcsec (was {})",
                self.centering_tolerance_arcsec
            ));
        }
        if !self.centering_close_enough_multiple.is_finite()
            || self.centering_close_enough_multiple < 0.0
        {
            problems.push(format!(
                "the centering close-enough multiple must be 0 or more (was {})",
                self.centering_close_enough_multiple
            ));
        }
        if problems.is_empty() {
            Ok(())
        } else {
            Err(format!(
                "Sequencer settings refused: {}.",
                problems.join("; ")
            ))
        }
    }

    /// The value as it is stored: the safety poll cadence and the retry
    /// counts inside their limits, and blank names and folders as unset.
    fn sanitized(mut self) -> Self {
        if self.safety_check_interval_secs != 0 {
            self.safety_check_interval_secs =
                super::effective_safety_check_interval_secs(self.safety_check_interval_secs);
        }
        self.device_retry = self.device_retry.clamped();
        self.reject_folder_path = non_blank(self.reject_folder_path);
        self.calibration_temperature_tolerance_c = self
            .calibration_temperature_tolerance_c
            .filter(|tolerance| tolerance.is_finite() && *tolerance >= 0.0);
        let profile = &mut self.observer_profile;
        for name in [
            &mut profile.observer_name,
            &mut profile.camera_make,
            &mut profile.camera_model,
            &mut profile.telescope_name,
        ] {
            *name = non_blank(name.take());
        }
        self
    }
}

fn non_blank(value: Option<String>) -> Option<String> {
    value
        .map(|text| text.trim().to_string())
        .filter(|text| !text.is_empty())
}

/// Declares [`Section`], its [`Section::ALL`] list and the name each is
/// announced under, from one list.
macro_rules! sections {
    ($($section:ident => $what:literal,)*) => {
        /// A part of [`RunConfig`] that changes, is carried to its derived
        /// copies and is announced as one.
        #[derive(Debug, Clone, Copy, PartialEq, Eq)]
        pub(crate) enum Section {
            $($section,)*
        }

        impl Section {
            const ALL: &'static [Section] = &[$(Section::$section,)*];

            /// The name the change is announced under in
            /// [`ExecutorEvent::RuntimeConfigUpdated`].
            pub(crate) fn what(self) -> &'static str {
                match self {
                    $(Section::$section => $what,)*
                }
            }
        }
    };
}

sections! {
    Dither => "dither",
    Autofocus => "autofocus",
    AutofocusInterval => "autofocus_interval",
    AltitudeFloor => "altitude_floor",
    MaxSunAltitude => "max_sun_altitude",
    FilterOffsets => "filter_offsets",
    SafetyFailMode => "safety_fail_mode",
    SafetyCheckInterval => "safety_check_interval",
    WeatherVerdictStaleness => "weather_verdict_staleness",
    WeatherResumeAfterSafe => "weather_resume_after_safe",
    DefaultQualityCheck => "default_quality_check",
    RejectFolderPath => "reject_folder_path",
    ObserverProfile => "observer_profile",
    Recovery => "recovery_config",
    DefaultAdaptiveExposure => "default_adaptive_exposure",
    ParkPolicy => "park_policy",
    DeviceRetries => "device_retries",
    MeridianFlip => "meridian_flip_config",
    StopOnQualityProblems => "stop_on_quality_problems",
    DecisionLogging => "decision_logging",
    CameraFileSaving => "camera_file_saving",
    FrameFormat => "frame_format",
    CalibrationTemperatureTolerance => "calibration_temperature_tolerance",
    CenteringTolerance => "centering_tolerance",
    AllowBlindSolve => "allow_blind_solve",
    FrameWatch => "frame_watch",
    TemperatureCompensation => "temperature_compensation",
    LastPolarAlignment => "last_polar_alignment",
}

/// The sections in which `new` differs from `old`.
fn changed_sections(old: &RunConfig, new: &RunConfig) -> Vec<Section> {
    // Destructured so a new field cannot be added without naming its section.
    let RunConfig {
        dither,
        autofocus,
        autofocus_interval_frames,
        autofocus_interval_minutes,
        altitude_floor,
        max_sun_altitude_degrees,
        filter_focus_offsets,
        filter_focus_reference,
        safety_fail_mode,
        safety_check_interval_secs,
        weather_verdict_staleness_secs,
        weather_resume_after_safe_secs,
        default_quality_check,
        reject_folder_path,
        observer_profile,
        recovery,
        default_adaptive_exposure,
        park_policy,
        device_retry,
        meridian_flip,
        stop_on_quality_problems,
        decision_logging_enabled,
        camera_file_saving,
        frame_format,
        calibration_temperature_tolerance_c,
        centering_tolerance_arcsec,
        centering_close_enough_multiple,
        allow_blind_solve,
        frame_watch,
        temperature_compensation,
        last_polar_alignment,
    } = new;
    [
        (Section::Dither, *dither != old.dither),
        (Section::Autofocus, *autofocus != old.autofocus),
        (
            Section::AutofocusInterval,
            *autofocus_interval_frames != old.autofocus_interval_frames
                || *autofocus_interval_minutes != old.autofocus_interval_minutes,
        ),
        (
            Section::AltitudeFloor,
            *altitude_floor != old.altitude_floor,
        ),
        (
            Section::MaxSunAltitude,
            *max_sun_altitude_degrees != old.max_sun_altitude_degrees,
        ),
        (
            Section::FilterOffsets,
            *filter_focus_offsets != old.filter_focus_offsets
                || *filter_focus_reference != old.filter_focus_reference,
        ),
        (
            Section::SafetyFailMode,
            *safety_fail_mode != old.safety_fail_mode,
        ),
        (
            Section::SafetyCheckInterval,
            *safety_check_interval_secs != old.safety_check_interval_secs,
        ),
        (
            Section::WeatherVerdictStaleness,
            *weather_verdict_staleness_secs != old.weather_verdict_staleness_secs,
        ),
        (
            Section::WeatherResumeAfterSafe,
            *weather_resume_after_safe_secs != old.weather_resume_after_safe_secs,
        ),
        (
            Section::DefaultQualityCheck,
            *default_quality_check != old.default_quality_check,
        ),
        (
            Section::RejectFolderPath,
            *reject_folder_path != old.reject_folder_path,
        ),
        (
            Section::ObserverProfile,
            *observer_profile != old.observer_profile,
        ),
        (Section::Recovery, *recovery != old.recovery),
        (
            Section::DefaultAdaptiveExposure,
            *default_adaptive_exposure != old.default_adaptive_exposure,
        ),
        (Section::ParkPolicy, *park_policy != old.park_policy),
        (Section::DeviceRetries, *device_retry != old.device_retry),
        (Section::MeridianFlip, *meridian_flip != old.meridian_flip),
        (
            Section::StopOnQualityProblems,
            *stop_on_quality_problems != old.stop_on_quality_problems,
        ),
        (
            Section::DecisionLogging,
            *decision_logging_enabled != old.decision_logging_enabled,
        ),
        (
            Section::CameraFileSaving,
            *camera_file_saving != old.camera_file_saving,
        ),
        (Section::FrameFormat, *frame_format != old.frame_format),
        (
            Section::CalibrationTemperatureTolerance,
            *calibration_temperature_tolerance_c != old.calibration_temperature_tolerance_c,
        ),
        (
            Section::CenteringTolerance,
            *centering_tolerance_arcsec != old.centering_tolerance_arcsec
                || *centering_close_enough_multiple != old.centering_close_enough_multiple,
        ),
        (
            Section::AllowBlindSolve,
            *allow_blind_solve != old.allow_blind_solve,
        ),
        (Section::FrameWatch, *frame_watch != old.frame_watch),
        (
            Section::TemperatureCompensation,
            *temperature_compensation != old.temperature_compensation,
        ),
        (
            Section::LastPolarAlignment,
            *last_polar_alignment != old.last_polar_alignment,
        ),
    ]
    .into_iter()
    .filter_map(|(section, changed)| changed.then_some(section))
    .collect()
}

/// When a projection runs.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Projection {
    /// A run is starting on trigger state that was just reset.
    Start,
    /// The operator changed a setting.
    Change,
}

/// Copies of settings that the node tree's contexts hold as shared handles.
/// A run's context takes clones of these, so a change reaches a running
/// sequence without the context being rebuilt.
#[derive(Clone)]
pub(crate) struct ConfigSlots {
    pub device_retry: DeviceRetryHandle,
    pub safety_fail_mode: Arc<StdRwLock<SafetyFailMode>>,
    pub default_adaptive_exposure: Arc<RwLock<Option<AdaptiveExposureConfig>>>,
    pub decision_logging_enabled: Arc<AtomicBool>,
}

/// The current [`RunConfig`], shared by the executor, the run's tasks and
/// the trigger-run instructions.
#[derive(Clone)]
pub struct RunConfigStore {
    inner: Arc<StoreInner>,
}

struct StoreInner {
    config: StdRwLock<RunConfig>,
    /// Autofocus tuning of the loaded sequence's first Autofocus node, read
    /// at each start.
    sequence_autofocus: StdRwLock<Option<AutofocusConfig>>,
    /// Whether the loaded sequence's first enabled Center step syncs the
    /// mount, read at each start; `None` without a Center step.
    sequence_center_sync: StdRwLock<Option<bool>>,
    slots: ConfigSlots,
    /// Held across read-modify-apply so two setters cannot lose each
    /// other's change.
    applying: tokio::sync::Mutex<()>,
}

impl std::fmt::Debug for RunConfigStore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("RunConfigStore")
            .field(&*self.inner.config.read())
            .finish()
    }
}

impl Default for RunConfigStore {
    fn default() -> Self {
        Self::new(RunConfig::default())
    }
}

impl RunConfigStore {
    pub fn new(config: RunConfig) -> Self {
        let config = config.sanitized();
        let slots = ConfigSlots {
            device_retry: DeviceRetryHandle::new(config.device_retry),
            safety_fail_mode: Arc::new(StdRwLock::new(config.safety_fail_mode)),
            default_adaptive_exposure: Arc::new(RwLock::new(
                config.default_adaptive_exposure.clone(),
            )),
            decision_logging_enabled: Arc::new(AtomicBool::new(config.decision_logging_enabled)),
        };
        Self {
            inner: Arc::new(StoreInner {
                config: StdRwLock::new(config),
                sequence_autofocus: StdRwLock::new(None),
                sequence_center_sync: StdRwLock::new(None),
                slots,
                applying: tokio::sync::Mutex::new(()),
            }),
        }
    }

    /// The current settings. Hold the guard for a field read, not across an
    /// await.
    pub fn read(&self) -> parking_lot::RwLockReadGuard<'_, RunConfig> {
        self.inner.config.read()
    }

    /// Change the stored value in place, carrying nothing and announcing
    /// nothing: for tests that hold a trigger state without an executor.
    #[cfg(test)]
    pub(crate) fn edit(&self, edit: impl FnOnce(&mut RunConfig)) {
        edit(&mut self.inner.config.write());
    }

    pub fn snapshot(&self) -> RunConfig {
        self.inner.config.read().clone()
    }

    /// The site's altitude floor as the settings hold it now.
    pub fn altitude_floor(&self) -> Option<crate::scheduling::AltitudeFloor> {
        self.inner.config.read().altitude_floor.clone()
    }

    pub(crate) fn slots(&self) -> &ConfigSlots {
        &self.inner.slots
    }

    /// The tuning a trigger-fired autofocus uses: the operator's settings
    /// when the app pushed them, else the loaded sequence's first Autofocus
    /// node, else `None` (library defaults).
    pub(crate) fn trigger_autofocus(&self) -> Option<AutofocusConfig> {
        self.inner
            .config
            .read()
            .autofocus
            .clone()
            .or_else(|| self.inner.sequence_autofocus.read().clone())
    }

    /// The frame watch's settings: the operator's, else those `plan` carries
    /// (a plan saved before the setting moved here, as a checkpoint keeps
    /// it), else the defaults.
    pub(crate) fn frame_watch(
        &self,
        plan: Option<&crate::SequenceDefinition>,
    ) -> crate::frame_watch::FrameWatchConfig {
        if let Some(pushed) = self.inner.config.read().frame_watch.clone() {
            return pushed;
        }
        let Some(carried) =
            plan.and_then(|plan| crate::frame_watch::FrameWatchConfig::carried_by(&plan.metadata))
        else {
            return crate::frame_watch::FrameWatchConfig::default();
        };
        carried
    }

    /// The compensation between light frames: the operator's, once the app
    /// has sent it, else what the run's plan carried (`carried`, from
    /// [`crate::temperature_compensation::FocusCompensationSettings::carried_by`]).
    /// `None` is no compensation.
    pub(crate) fn compensation_between_frames(
        &self,
        carried: Option<crate::temperature_compensation::FocusCompensationSettings>,
    ) -> Option<crate::temperature_compensation::FocusCompensationSettings> {
        match self.inner.config.read().temperature_compensation {
            Some(pushed) => pushed.settings(),
            None => carried,
        }
    }

    /// Record the starting sequence's own autofocus tuning.
    pub(crate) fn set_sequence_autofocus(&self, config: Option<AutofocusConfig>) {
        *self.inner.sequence_autofocus.write() = config;
    }

    /// Whether the run's own recenters sync the mount: as the sequence's
    /// first enabled Center step does, and without one, yes.
    pub(crate) fn recenter_syncs_mount(&self) -> bool {
        *self.inner.sequence_center_sync.read() != Some(false)
    }

    /// Record the starting sequence's Center sync choice.
    pub(crate) fn set_sequence_center_sync(&self, sync_mount: Option<bool>) {
        *self.inner.sequence_center_sync.write() = sync_mount;
    }

    /// Make `new` the settings: store it, carry each changed section to its
    /// derived copies and announce each changed section once. A value equal
    /// to the current one does nothing; one that fails
    /// [`RunConfig::validate`] changes nothing and says why.
    ///
    /// A value with no site keeps the site the store holds: the app sends
    /// none when the operator has not configured one, and a resumed run's
    /// site from its checkpoint must survive that.
    pub(crate) async fn apply(
        &self,
        new: RunConfig,
        triggers: &Arc<RwLock<TriggerManager>>,
        run: &RunCell,
    ) -> Result<(), String> {
        let _applying = self.inner.applying.lock().await;
        self.apply_locked(new, triggers, run).await
    }

    /// Change the settings in place; see [`Self::apply`].
    pub(crate) async fn update(
        &self,
        triggers: &Arc<RwLock<TriggerManager>>,
        run: &RunCell,
        edit: impl FnOnce(&mut RunConfig),
    ) -> Result<(), String> {
        let _applying = self.inner.applying.lock().await;
        let mut new = self.snapshot();
        edit(&mut new);
        self.apply_locked(new, triggers, run).await
    }

    async fn apply_locked(
        &self,
        new: RunConfig,
        triggers: &Arc<RwLock<TriggerManager>>,
        run: &RunCell,
    ) -> Result<(), String> {
        new.validate()?;
        let new = new.sanitized();
        let changed = changed_sections(&self.inner.config.read(), &new);
        if changed.is_empty() {
            return Ok(());
        }
        *self.inner.config.write() = new.clone();
        self.project_slots(&new, &changed).await;
        {
            let mut manager = triggers.write().await;
            project_onto_triggers(&mut manager, &new, &changed, Projection::Change).await;
        }
        for section in changed {
            tracing::info!("Run setting changed: {}", section.what());
            run.emit(ExecutorEvent::RuntimeConfigUpdated {
                what: section.what().to_string(),
            });
        }
        Ok(())
    }

    /// Carry every setting onto the trigger state and triggers of a run that
    /// is starting. Nothing is announced: nothing changed.
    pub(crate) async fn project_at_start(&self, manager: &mut TriggerManager) {
        let config = self.snapshot();
        project_onto_triggers(manager, &config, Section::ALL, Projection::Start).await;
    }

    async fn project_slots(&self, config: &RunConfig, sections: &[Section]) {
        let slots = &self.inner.slots;
        for section in sections {
            match section {
                Section::DeviceRetries => slots.device_retry.set(config.device_retry),
                Section::SafetyFailMode => {
                    *slots.safety_fail_mode.write() = config.safety_fail_mode
                }
                Section::DefaultAdaptiveExposure => {
                    *slots.default_adaptive_exposure.write().await =
                        config.default_adaptive_exposure.clone()
                }
                Section::DecisionLogging => slots
                    .decision_logging_enabled
                    .store(config.decision_logging_enabled, Ordering::Relaxed),
                _ => {}
            }
        }
    }
}

/// Carry `sections` of `config` onto the standard triggers and the trigger
/// state.
async fn project_onto_triggers(
    manager: &mut TriggerManager,
    config: &RunConfig,
    sections: &[Section],
    projection: Projection,
) {
    if sections.contains(&Section::AutofocusInterval) {
        if let Some(trigger) =
            manager.standard_mut(crate::triggers::StandardTrigger::AutofocusInterval)
        {
            if let TriggerType::AutofocusInterval {
                every_n_frames,
                every_minutes,
            } = &mut trigger.trigger_type
            {
                if let Some(frames) = config.autofocus_interval_frames {
                    *every_n_frames = frames;
                }
                if let Some(minutes) = config.autofocus_interval_minutes {
                    *every_minutes = minutes;
                }
            }
        }
    }
    // A start leaves the flip trigger as it stands: the trigger has held the
    // operator's settings since they were pushed.
    if projection == Projection::Change && sections.contains(&Section::MeridianFlip) {
        if let Some(flip) = &config.meridian_flip {
            if !manager.set_meridian_flip_config(flip.clone()) {
                tracing::warn!(
                    "Meridian-flip settings could not be applied: no 'meridian_flip' trigger \
                     is registered. The flip would run on Rust defaults."
                );
            }
        }
    }
    let trigger_flip_settle = manager.meridian_flip_config().map(GuiderSettle::from);
    let state = manager.state();
    let mut state = state.write().await;
    project_onto_trigger_state(
        &mut state,
        config,
        sections,
        projection,
        trigger_flip_settle,
    );
}

/// The one writer of the settings `TriggerState` keeps a copy of; it reads
/// the others from the store.
fn project_onto_trigger_state(
    state: &mut TriggerState,
    config: &RunConfig,
    sections: &[Section],
    projection: Projection,
    trigger_flip_settle: Option<GuiderSettle>,
) {
    if !sections
        .iter()
        .any(|section| matches!(section, Section::MeridianFlip))
    {
        return;
    }
    match projection {
        Projection::Start => state.settings.guiding_settle = trigger_flip_settle,
        Projection::Change => {
            if let Some(flip) = &config.meridian_flip {
                state.settings.guiding_settle = Some(GuiderSettle::from(flip));
            }
        }
    }
}

/// What the next start consumes and no later one sees.
#[derive(Debug, Default)]
pub(crate) struct RunStaging {
    /// The operator's Resume / Restart choice from the session-handoff
    /// dialog: `target_id` -> `filter` -> seconds already captured. Resume
    /// carries the earlier totals, Restart an empty map for the target, and
    /// a target with no entry keeps what the run would otherwise start with.
    pub integration_carry_over: HashMap<String, HashMap<String, f64>>,
}

impl RunStaging {
    /// Give the starting run its per-target integration accounting.
    ///
    /// The checkpoint's accounting goes in first and the operator's choice
    /// on top of it, target by target. `restore_snapshot` replaces the whole
    /// registry, so the other order would discard the operator's choice on
    /// every checkpoint resume.
    pub(crate) async fn seed_budget(
        self,
        registry: &BudgetRegistry,
        checkpoint: Option<BudgetRegistrySnapshot>,
    ) {
        if let Some(snapshot) = checkpoint {
            registry.restore_snapshot(snapshot).await;
        }
        for (target_id, per_filter) in self.integration_carry_over {
            tracing::info!(
                "Seeding integration carry-over for target_id={} ({} filter entries)",
                target_id,
                per_filter.len()
            );
            registry.seed_carry_over(&target_id, per_filter).await;
        }
    }
}

/// Live sky readings the app pushes: a feed, not settings. Each setter
/// writes its slot directly; a run's context takes clones of the slots.
#[derive(Clone)]
pub(crate) struct SkyFeed {
    pub sky_brightness_mag: Arc<RwLock<Option<f64>>>,
    pub cloud_motion: Arc<RwLock<CloudMotionSnapshot>>,
    pub transparency: Arc<RwLock<Option<f64>>>,
    pub transparency_backup: Arc<RwLock<Option<TransparencyBackupPlan>>>,
    pub conditions_score: Arc<RwLock<Option<ConditionsScore>>>,
}

impl SkyFeed {
    pub(crate) fn new() -> Self {
        Self {
            sky_brightness_mag: Arc::new(RwLock::new(None)),
            cloud_motion: Arc::new(RwLock::new(CloudMotionSnapshot::default())),
            transparency: Arc::new(RwLock::new(None)),
            transparency_backup: Arc::new(RwLock::new(None)),
            conditions_score: Arc::new(RwLock::new(None)),
        }
    }

    /// A run starts without the readings taken for the run before it. The
    /// conditions score and the backup plan carry over.
    pub(crate) async fn begin_run(&self) {
        *self.sky_brightness_mag.write().await = None;
        *self.cloud_motion.write().await = CloudMotionSnapshot::default();
        *self.transparency.write().await = None;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::sync::broadcast;

    struct Rig {
        store: RunConfigStore,
        triggers: Arc<RwLock<TriggerManager>>,
        run: RunCell,
        events: broadcast::Receiver<ExecutorEvent>,
    }

    fn rig() -> Rig {
        let (tx, events) = broadcast::channel(64);
        let mut manager = TriggerManager::new();
        manager.create_standard_triggers();
        let store = RunConfigStore::default();
        manager.share_run_config(store.clone());
        Rig {
            store,
            triggers: Arc::new(RwLock::new(manager)),
            run: RunCell::new(tx),
            events,
        }
    }

    impl Rig {
        async fn update(&self, edit: impl FnOnce(&mut RunConfig)) {
            self.store
                .update(&self.triggers, &self.run, edit)
                .await
                .expect("the settings apply");
        }

        fn announced(&mut self) -> Vec<String> {
            let mut out = Vec::new();
            while let Ok(event) = self.events.try_recv() {
                if let ExecutorEvent::RuntimeConfigUpdated { what } = event {
                    out.push(what);
                }
            }
            out
        }

        async fn trigger_state<R>(&self, read: impl FnOnce(&TriggerState) -> R) -> R {
            let state = self.triggers.read().await.state();
            let state = state.read().await;
            read(&state)
        }
    }

    #[tokio::test]
    async fn a_change_is_announced_once_and_an_equal_value_not_at_all() {
        let mut rig = rig();
        rig.update(|config| config.dither.pixels = 7.5).await;
        assert_eq!(rig.announced(), vec!["dither"]);

        rig.update(|config| config.dither.pixels = 7.5).await;
        assert!(rig.announced().is_empty());
    }

    #[tokio::test]
    async fn one_apply_announces_each_changed_section() {
        let mut rig = rig();
        let mut config = rig.store.snapshot();
        config.max_sun_altitude_degrees = Some(-15.0);
        config.park_policy.park_before_dawn = false;
        rig.store
            .apply(config, &rig.triggers, &rig.run)
            .await
            .expect("the settings apply");

        assert_eq!(rig.announced(), vec!["max_sun_altitude", "park_policy"]);
    }

    #[tokio::test]
    async fn the_max_sun_altitude_default_is_resolved_in_one_place() {
        let rig = rig();
        for unusable in [None, Some(f64::NAN), Some(f64::INFINITY)] {
            let config = RunConfig {
                max_sun_altitude_degrees: unusable,
                ..RunConfig::default()
            };
            assert_eq!(
                config.max_sun_altitude(),
                crate::instructions::DEFAULT_MAX_SUN_ALTITUDE_DEGREES
            );
        }

        rig.update(|config| config.max_sun_altitude_degrees = Some(-6.0))
            .await;
        assert_eq!(rig.store.read().max_sun_altitude(), -6.0);
        assert_eq!(
            rig.trigger_state(|state| state.run_config.read().max_sun_altitude())
                .await,
            -6.0
        );

        rig.update(|config| config.max_sun_altitude_degrees = None)
            .await;
        assert_eq!(
            rig.trigger_state(|state| state.run_config.read().max_sun_altitude())
                .await,
            crate::instructions::DEFAULT_MAX_SUN_ALTITUDE_DEGREES
        );
    }

    #[tokio::test]
    async fn settings_reach_the_trigger_state_and_the_context_slots() {
        let rig = rig();
        rig.update(|config| {
            config.dither.settle_pixels = 0.5;
            config.dither.settle_time = 8.0;
            config.dither.settle_timeout = 60.0;
            config.stop_on_quality_problems = true;
            config.safety_fail_mode = SafetyFailMode::WarnOnly;
            config.device_retry = DeviceRetryPolicy {
                camera_retries: 1,
                filter_wheel_retries: 7,
            };
            config.decision_logging_enabled = false;
            config.autofocus_interval_frames = Some(40);
            config.autofocus_interval_minutes = Some(45);
        })
        .await;

        let (settle, stops, fail_mode) = rig
            .trigger_state(|state| {
                (
                    GuiderSettle::from(&state.run_config.read().dither),
                    state.stops_on_quality_problems(),
                    state.run_config.read().safety_fail_mode,
                )
            })
            .await;
        assert_eq!(
            settle,
            GuiderSettle {
                pixels: 0.5,
                time_secs: 8.0,
                timeout_secs: 60.0
            }
        );
        assert!(stops);
        assert_eq!(fail_mode, SafetyFailMode::WarnOnly);

        let slots = rig.store.slots();
        assert_eq!(*slots.safety_fail_mode.read(), SafetyFailMode::WarnOnly);
        assert_eq!(
            slots.device_retry.get(),
            DeviceRetryPolicy {
                camera_retries: 1,
                filter_wheel_retries: 7,
            }
        );
        assert!(!slots.decision_logging_enabled.load(Ordering::Relaxed));

        let manager = rig.triggers.read().await;
        let interval = manager
            .triggers()
            .iter()
            .find(|trigger| trigger.id == "autofocus_interval")
            .map(|trigger| trigger.trigger_type.clone());
        assert!(matches!(
            interval,
            Some(TriggerType::AutofocusInterval {
                every_n_frames: 40,
                every_minutes: 45
            })
        ));
    }

    /// The altitude floor the app sends reaches the trigger monitor at once.
    #[tokio::test]
    async fn the_altitude_floor_reaches_the_trigger_state_when_sent() {
        let rig = rig();
        let floor = crate::scheduling::AltitudeFloor::flat(27.0);
        rig.update(|config| config.altitude_floor = Some(floor.clone()))
            .await;
        assert_eq!(
            rig.trigger_state(|state| state.run_config.altitude_floor())
                .await,
            Some(floor.clone())
        );
        assert_eq!(rig.store.altitude_floor(), Some(floor));
    }

    /// The floor is sent as samples by azimuth, as the app's `AltitudeFloor`
    /// writes it.
    #[test]
    fn the_altitude_floor_is_read_from_the_apps_wire_form() {
        let config: RunConfig = serde_json::from_str(
            r#"{"altitude_floor": {"samples": [{"az": 0.0, "alt": 0.0}, {"az": 90.0, "alt": 40.0}]}}"#,
        )
        .expect("the wire form");
        let floor = config.altitude_floor.expect("a floor");
        assert_eq!(floor.at_azimuth(90.0), 40.0);
        assert_eq!(floor.at_azimuth(45.0), 20.0);
    }

    /// The 2026-12-16 field test: 0 frames was refused, so the operator set
    /// 500 to stop interval autofocus. 0 turns the frame cadence off.
    #[tokio::test]
    async fn an_autofocus_interval_of_0_frames_turns_the_frame_cadence_off() {
        let rig = rig();
        let mut config = rig.store.snapshot();
        config.autofocus_interval_frames = Some(0);
        assert_eq!(config.validate(), Ok(()));
        rig.store
            .apply(config, &rig.triggers, &rig.run)
            .await
            .expect("0 frames is accepted");
        let manager = rig.triggers.read().await;
        let interval = manager
            .triggers()
            .iter()
            .find(|trigger| trigger.id == "autofocus_interval")
            .map(|trigger| trigger.trigger_type.clone());
        assert!(matches!(
            interval,
            Some(TriggerType::AutofocusInterval {
                every_n_frames: 0,
                every_minutes: 0
            })
        ));
    }

    #[tokio::test]
    async fn a_config_that_fails_validation_changes_nothing() {
        let mut rig = rig();
        let mut config = rig.store.snapshot();
        config.dither.pixels = 9.0;
        config.recovery.retry_interval_secs = 0.0;
        let refused = rig
            .store
            .apply(config, &rig.triggers, &rig.run)
            .await
            .expect_err("a 0 s retry is refused");
        assert!(refused.contains("recovery retry interval"), "{refused}");
        assert_eq!(rig.store.snapshot(), RunConfig::default());
        assert!(rig.announced().is_empty());

        for config in [
            RunConfig {
                safety_check_interval_secs: 4,
                ..RunConfig::default()
            },
            RunConfig {
                device_retry: DeviceRetryPolicy {
                    camera_retries: crate::instructions::MAX_DEVICE_RETRIES + 1,
                    filter_wheel_retries: 0,
                },
                ..RunConfig::default()
            },
            RunConfig {
                meridian_flip: Some(MeridianFlipConfig {
                    max_retries: 2,
                    retry_delays_secs: Vec::new(),
                    ..MeridianFlipConfig::default()
                }),
                ..RunConfig::default()
            },
        ] {
            assert!(config.validate().is_err(), "{config:?}");
        }
        assert_eq!(RunConfig::default().validate(), Ok(()));
    }

    #[tokio::test]
    async fn blank_names_are_unset_and_each_grading_check_is_its_own_setting() {
        let rig = rig();
        rig.update(|config| {
            config.reject_folder_path = Some("   ".to_string());
            config.observer_profile.observer_name = Some("  Ada  ".to_string());
            config.observer_profile.telescope_name = Some(String::new());
            config.default_quality_check = Some(crate::quality::ImageQualityCheck {
                hfr_threshold: None,
                hfr_baseline_percent: None,
                eccentricity_threshold: None,
                eccentricity_baseline_percent: None,
                star_count_min: Some(20),
                star_count_drop_percent: None,
                guide_rms_limit_arcsec: None,
                guide_peak_limit_arcsec: None,
                max_consecutive_rejects: 3,
            });
        })
        .await;
        let config = rig.store.snapshot();
        assert_eq!(config.reject_folder_path, None);
        assert_eq!(
            config.observer_profile.observer_name.as_deref(),
            Some("Ada")
        );
        assert_eq!(config.observer_profile.telescope_name, None);
        // The relative star-count check is a setting of its own: a floor
        // the operator set does not turn it on behind their back.
        assert_eq!(
            config
                .default_quality_check
                .and_then(|check| check.star_count_drop_percent),
            None
        );
    }

    /// The app builds the config it sends from its settings
    /// (`RunConfigSync.build`); its test writes what default settings make to
    /// this file. Every key there must be a field here: a misspelled key would
    /// load as the field's default without a word.
    #[test]
    fn every_key_the_app_sends_is_a_setting_the_executor_reads() {
        fn key_paths(value: &serde_json::Value, prefix: &str, out: &mut Vec<String>) {
            if let serde_json::Value::Object(map) = value {
                for (key, child) in map {
                    let path = format!("{prefix}{key}");
                    out.push(path.clone());
                    // Maps keyed by filter name are data, not fields.
                    let data_map = key.starts_with("per_filter_")
                        || key == "filter_focus_offsets"
                        || key == "filter_settings";
                    if !data_map {
                        key_paths(child, &format!("{path}."), out);
                    }
                }
            }
        }
        let sent: serde_json::Value = skotiq_wire_fixtures::fixture_json("run_config_wire.json");
        let config: RunConfig =
            serde_json::from_value(sent.clone()).expect("the app's run config loads");
        assert_eq!(config.validate(), Ok(()));
        let read = serde_json::to_value(&config).expect("serializes");

        let (mut sent_paths, mut read_paths) = (Vec::new(), Vec::new());
        key_paths(&sent, "", &mut sent_paths);
        key_paths(&read, "", &mut read_paths);
        // The autofocus and meridian-flip sections are their nodes' JSON, which
        // names the node type as well.
        let node_type = |path: &str| path == "autofocus.type" || path == "meridian_flip.type";
        let unread: Vec<_> = sent_paths
            .iter()
            .filter(|path| !read_paths.contains(path) && !node_type(path))
            .collect();
        assert!(
            unread.is_empty(),
            "keys the executor does not read: {unread:?}"
        );
    }

    #[test]
    fn frame_saving_is_named_on_the_wire_as_the_app_stores_it() {
        let config: RunConfig = serde_json::from_str(
            r#"{"camera_file_saving": "both",
                "frame_format": {"format": "XISF", "xisf_compression": "zstd+sh", "xisf_checksums": true}}"#,
        )
        .expect("the frame settings load");
        assert_eq!(config.camera_file_saving, CameraFileSaving::Both);
        assert_eq!(config.frame_format.image_format(), ImageFormat::Xisf);
        assert_eq!(config.frame_format.extension(), "xisf");
        let options = config.frame_format.write_options().xisf;
        assert_eq!(
            options.compression,
            XisfCompression::from_name("zstd+sh").unwrap()
        );
        assert_eq!(options.checksum, Some(ChecksumAlgorithm::Sha1));

        let json = serde_json::to_value(&config).expect("serializes");
        assert_eq!(json["camera_file_saving"], "both");
        assert_eq!(json["frame_format"]["xisf_compression"], "zstd+sh");

        assert_eq!(RunConfig::default().frame_format.extension(), "fits");
        assert!(serde_json::from_str::<RunConfig>(
            r#"{"frame_format": {"xisf_compression": "rar"}}"#
        )
        .is_err());
    }

    /// The trigger monitor's altitude, dawn and meridian computations read
    /// the trigger state, which takes a saved sun limit, park policy or flip
    /// setting at once: safety limits do not wait for a step.
    #[tokio::test]
    async fn a_saved_limit_reaches_the_next_trigger_computation_at_once() {
        let rig = rig();
        rig.update(|config| {
            config.max_sun_altitude_degrees = Some(-15.0);
            config.meridian_flip = Some(MeridianFlipConfig {
                minutes_past_meridian: 12.0,
                ..MeridianFlipConfig::default()
            });
        })
        .await;
        let sun = rig
            .trigger_state(|state| state.run_config.read().max_sun_altitude())
            .await;
        assert_eq!(sun, -15.0);
        assert_eq!(
            rig.triggers
                .read()
                .await
                .meridian_flip_config()
                .map(|flip| flip.minutes_past_meridian),
            Some(12.0)
        );
    }

    /// A checkpoint keeps the plan as it was saved, and a plan saved before
    /// these settings moved to the run config carries them in its metadata,
    /// in the shape the app wrote then. They are read until the app sends
    /// its own; once it has, an "off" stays off.
    #[tokio::test]
    async fn a_plan_saved_with_the_settings_in_its_metadata_is_read_until_the_app_sends_them() {
        let rig = rig();
        let mut plan = crate::SequenceDefinition::new("Saved".to_string());
        plan.metadata.insert(
            "frame_watch".to_string(),
            r#"{"drift_limit_arcsec":90.0,"use_first_frame_reference":true,"obstruction_detection":true,"obstruction_action":"notify","learned_horizon":[{"azimuth_deg":286.2,"altitude_deg":64.0}]}"#
                .to_string(),
        );
        plan.metadata.insert(
            "temperature_compensation".to_string(),
            r#"{"steps_per_degree":-12.5,"min_steps":5}"#.to_string(),
        );
        let carried = crate::temperature_compensation::FocusCompensationSettings::carried_by(&plan);

        let watch = rig.store.frame_watch(Some(&plan));
        assert_eq!(watch.drift_limit_arcsec, Some(90.0));
        assert!(watch.obstruction_detection);
        assert_eq!(watch.learned_horizon.len(), 1);
        assert_eq!(
            rig.store.compensation_between_frames(carried),
            Some(crate::temperature_compensation::FocusCompensationSettings {
                steps_per_degree: -12.5,
                min_steps: 5
            })
        );

        rig.update(|config| {
            config.frame_watch = Some(crate::frame_watch::FrameWatchConfig::default());
            config.temperature_compensation =
                Some(crate::temperature_compensation::BetweenFramesCompensation {
                    enabled: false,
                    steps_per_degree: -12.5,
                    min_steps: 5,
                });
        })
        .await;
        assert_eq!(
            rig.store.frame_watch(Some(&plan)),
            crate::frame_watch::FrameWatchConfig::default()
        );
        assert_eq!(rig.store.compensation_between_frames(carried), None);
    }

    #[tokio::test]
    async fn the_operators_autofocus_tuning_takes_precedence_over_the_sequences() {
        let rig = rig();
        assert!(rig.store.trigger_autofocus().is_none());

        let from_node = AutofocusConfig {
            step_size: 55,
            ..AutofocusConfig::default()
        };
        rig.store.set_sequence_autofocus(Some(from_node));
        assert_eq!(rig.store.trigger_autofocus().map(|c| c.step_size), Some(55));

        let from_operator = AutofocusConfig {
            step_size: 80,
            ..AutofocusConfig::default()
        };
        rig.update(|config| config.autofocus = Some(from_operator))
            .await;
        assert_eq!(rig.store.trigger_autofocus().map(|c| c.step_size), Some(80));

        // The next sequence has no Autofocus node: the operator's tuning
        // stays, and the earlier sequence's does not come back.
        rig.store.set_sequence_autofocus(None);
        assert_eq!(rig.store.trigger_autofocus().map(|c| c.step_size), Some(80));
    }

    #[test]
    fn a_config_with_missing_fields_loads_with_defaults() {
        let partial: RunConfig = serde_json::from_str(
            r#"{"autofocus_interval_frames": 12, "park_policy": {"park_before_dawn": false}}"#,
        )
        .expect("a partial config loads");
        assert_eq!(partial.autofocus_interval_frames, Some(12));
        assert!(!partial.park_policy.park_before_dawn);
        assert!(partial.park_policy.park_on_unsafe_weather);
        assert!(partial.decision_logging_enabled);
        assert_eq!(
            RunConfig {
                autofocus_interval_frames: None,
                park_policy: ParkPolicy::default(),
                ..partial
            },
            RunConfig::default()
        );

        let empty: RunConfig = serde_json::from_str("{}").expect("an empty config loads");
        assert_eq!(empty, RunConfig::default());
    }

    #[test]
    fn a_config_survives_a_round_trip() {
        let config = RunConfig {
            max_sun_altitude_degrees: Some(-8.0),
            filter_focus_offsets: HashMap::from([("Ha".to_string(), 250)]),
            safety_fail_mode: SafetyFailMode::FailOpen,
            autofocus: Some(AutofocusConfig::default()),
            autofocus_interval_frames: Some(12),
            meridian_flip: Some(MeridianFlipConfig::default()),
            stop_on_quality_problems: true,
            decision_logging_enabled: false,
            device_retry: DeviceRetryPolicy {
                camera_retries: 5,
                filter_wheel_retries: 0,
            },
            ..RunConfig::default()
        };
        let json = serde_json::to_string(&config).expect("serializes");
        let back: RunConfig = serde_json::from_str(&json).expect("deserializes");
        assert_eq!(back, config);
    }
}
