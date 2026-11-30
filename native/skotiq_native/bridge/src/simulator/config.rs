//! What the simulator is told by its environment, read once per process.
//!
//! Every `SKOTIQ_SIM_*` switch is read here, on the simulator's first use of
//! any of them, and nowhere else; the names are the ones `tools/harness` sets.
//! A value that cannot be used is logged as an error and the switch keeps its
//! default, so a typo never quietly means something else.

use crate::simulator::camera::SimCameraTraits;
use std::ffi::OsString;
use std::path::PathBuf;
use std::sync::OnceLock;

/// `SKOTIQ_SIM_CAMERA_TRAITS` gives the simulated imaging camera limits of real
/// cameras the default simulator does not have, as a comma-separated list:
/// `no-gain` (no gain or offset control, as FLI and Atik CCDs), `no-cooler`,
/// `cooler-unreported` (a cooler that cannot say whether it is on until
/// Skotiq sets it, as FLI and Moravian), and `dslr` (a DSLR: its sensitivity
/// is the camera's ISO speeds, with no cooler and no offset, so every DSLR
/// screen can be driven without a body on the desk; like a real body it
/// reports no sensor temperature).
pub(crate) const CAMERA_TRAITS: &str = "SKOTIQ_SIM_CAMERA_TRAITS";

/// Degrees Celsius per hour the simulated focuser's temperature probe falls,
/// from the first read on. Unset keeps the probe at a constant 20 C, so a
/// temperature refocus trigger never fires and focus never drifts; a soak run
/// sets it so the temperature trigger, the HFR trigger and autofocus have
/// something real to respond to.
pub(crate) const NIGHT_COOLING: &str = "SKOTIQ_SIM_NIGHT_COOLING_C_PER_HOUR";

/// Steps per second the simulated focuser travels. Unset, a move lands at
/// once. Set, a move returns as soon as it starts and the focuser then reports
/// `moving` and the positions it passes until it arrives, as the ZWO EAF does.
const FOCUSER_STEPS_PER_SEC: &str = "SKOTIQ_SIM_FOCUSER_STEPS_PER_SEC";

/// The central obstruction, as a diameter ratio (0.35 for a Newtonian's
/// secondary). Unset is an unobstructed telescope whose defocused stars stay
/// Gaussian; set, defocused stars render as donuts the star detector misses,
/// as the owner's 10" f/4 Newtonian's do.
const OBSTRUCTION: &str = "SKOTIQ_SIM_OBSTRUCTION";

/// Scale on every simulated star's flux. A narrowband filter passes a few
/// percent of a star's broadband light; 1 (unset) keeps the broadband field.
const STAR_FLUX_SCALE: &str = "SKOTIQ_SIM_STAR_FLUX_SCALE";

/// Twilight for sky flats: the flat illumination halves every that many
/// seconds (dusk), or doubles for a negative value (dawn), counted from the
/// first flat frame. Unset keeps a constant panel-like illumination.
const SKY_FLAT_HALF_LIFE: &str = "SKOTIQ_SIM_SKY_FLAT_HALF_LIFE_S";

/// The simulated slew rate in degrees per second; a live drive sets a
/// hardware-like 3-6 to watch a slew take real time.
const SLEW_DEG_PER_SEC: &str = "SKOTIQ_SIM_SLEW_DEG_PER_SEC";

/// Milliseconds the simulated mount keeps reporting `slewing == false`,
/// without moving, after it accepts a slew, as ASCOM drivers do.
const SLEW_START_LAG: &str = "SKOTIQ_SIM_SLEW_START_LAG_MS";

/// A recorded night the simulated camera answers lights from.
const REPLAY: &str = "SKOTIQ_SIM_REPLAY";

/// The faults armed at start; see [`crate::simulator::faults`].
pub(crate) const FAULTS: &str = "SKOTIQ_SIM_FAULTS";

/// The seed of the faults' random triggers.
const FAULT_SEED: &str = "SKOTIQ_SIM_FAULT_SEED";

/// The frame of the simulated mount: `jnow` (the default) or `j2000`.
const MOUNT_FRAME: &str = "SKOTIQ_SIM_MOUNT_FRAME";

/// Simulated slew rate, degrees of arc per second, unless
/// `SKOTIQ_SIM_SLEW_DEG_PER_SEC` names another.
///
/// Far brisker than real hardware (a good GEM manages 3-6 °/s) for the same
/// reason the cooler ramp is: the motion has to complete inside a test or a
/// sequence node's budget. It still takes observable time: a slew that snaps
/// to the target never reports `slewing`, and every wait-for-motion path in
/// the app would then complete before the mount had moved.
pub(crate) const DEFAULT_SLEW_DEG_PER_SEC: f64 = 180.0;

/// The coordinate frame the simulated mount keeps, accepts and reports.
///
/// Real GOTO mounts speak coordinates of date (see
/// `device_manager::epoch`), so the device layer precesses what it sends to
/// them and reads back of-date positions. The simulator is a JNow mount by
/// default; `SKOTIQ_SIM_MOUNT_FRAME=j2000` keeps raw J2000 for a run that
/// needs catalog numbers to round-trip through the mount unchanged.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SimMountFrame {
    /// Mean-of-date, like an ASCOM topocentric, INDI EOD, OnStep or LX200 mount.
    OfDate,
    /// Raw J2000: what is sent is what is stored and read back.
    J2000,
}

/// The simulator's switches.
#[derive(Debug)]
pub(crate) struct SimConfig {
    pub(crate) camera_traits: SimCameraTraits,
    pub(crate) night_cooling_c_per_hour: Option<f64>,
    pub(crate) focuser_steps_per_sec: Option<f64>,
    pub(crate) obstruction: Option<f64>,
    pub(crate) star_flux_scale: f64,
    pub(crate) sky_flat_half_life_s: Option<f64>,
    pub(crate) slew_deg_per_sec: f64,
    pub(crate) slew_start_lag_secs: f64,
    pub(crate) replay: Option<PathBuf>,
    /// The fault list as written, parsed where the faults are armed.
    pub(crate) faults: Option<String>,
    pub(crate) fault_seed: Option<u64>,
    pub(crate) mount_frame: SimMountFrame,
}

/// The simulator's switches, read from the environment on first use.
pub(crate) fn config() -> &'static SimConfig {
    static CONFIG: OnceLock<SimConfig> = OnceLock::new();
    CONFIG.get_or_init(|| SimConfig::read(|name| std::env::var_os(name)))
}

impl SimConfig {
    fn read(var: impl Fn(&str) -> Option<OsString>) -> Self {
        let text = |name: &str| var(name).and_then(|value| value.into_string().ok());
        Self {
            camera_traits: text(CAMERA_TRAITS)
                .as_deref()
                .map_or_else(SimCameraTraits::default, SimCameraTraits::parse),
            night_cooling_c_per_hour: text(NIGHT_COOLING).and_then(|raw| {
                match raw.trim().parse::<f64>() {
                    Ok(rate) if rate.is_finite() => Some(rate),
                    _ => {
                        tracing::error!(
                            "{}={:?} is not a number of degrees per hour; the simulated night stays at a constant temperature",
                            NIGHT_COOLING,
                            raw
                        );
                        None
                    }
                }
            }),
            focuser_steps_per_sec: text(FOCUSER_STEPS_PER_SEC)
                .and_then(|raw| raw.trim().parse::<f64>().ok())
                .filter(|rate| rate.is_finite() && *rate > 0.0),
            obstruction: text(OBSTRUCTION).and_then(|raw| match raw.trim().parse::<f64>() {
                Ok(ratio) if ratio.is_finite() && (0.05..=0.9).contains(&ratio) => Some(ratio),
                _ => {
                    tracing::error!(
                        "{OBSTRUCTION}={raw:?} is not a ratio between 0.05 and 0.9; \
                         simulated stars stay Gaussian"
                    );
                    None
                }
            }),
            star_flux_scale: text(STAR_FLUX_SCALE).map_or(1.0, |raw| {
                match raw.trim().parse::<f64>() {
                    Ok(scale) if scale.is_finite() && scale > 0.0 && scale <= 10.0 => scale,
                    _ => {
                        tracing::error!(
                            "{STAR_FLUX_SCALE}={raw:?} is not a scale above 0 and at most 10; \
                             simulated stars keep their flux"
                        );
                        1.0
                    }
                }
            }),
            sky_flat_half_life_s: text(SKY_FLAT_HALF_LIFE).and_then(|raw| {
                match raw.trim().parse::<f64>() {
                    Ok(value) if value.is_finite() && value.abs() >= 1.0 => Some(value),
                    _ => {
                        tracing::error!(
                            "{SKY_FLAT_HALF_LIFE}={raw:?} is not a number of seconds \
                             (at least 1 either way); simulated flats stay constant"
                        );
                        None
                    }
                }
            }),
            slew_deg_per_sec: text(SLEW_DEG_PER_SEC)
                .and_then(|raw| raw.trim().parse::<f64>().ok())
                .filter(|rate| rate.is_finite() && *rate > 0.0)
                .unwrap_or(DEFAULT_SLEW_DEG_PER_SEC),
            slew_start_lag_secs: text(SLEW_START_LAG)
                .and_then(|raw| raw.trim().parse::<f64>().ok())
                .filter(|ms| ms.is_finite() && *ms > 0.0)
                .map_or(0.0, |ms| ms / 1000.0),
            replay: var(REPLAY).map(PathBuf::from),
            faults: text(FAULTS),
            fault_seed: text(FAULT_SEED).and_then(|seed| seed.parse::<u64>().ok()),
            mount_frame: match text(MOUNT_FRAME) {
                None => SimMountFrame::OfDate,
                Some(value) => parse_mount_frame(&value).unwrap_or_else(|| {
                    tracing::error!(
                        "{}={:?} is not a frame (use jnow or j2000); the simulated mount stays of-date",
                        MOUNT_FRAME,
                        value
                    );
                    SimMountFrame::OfDate
                }),
            },
        }
    }
}

/// `None` for anything unrecognized.
fn parse_mount_frame(value: &str) -> Option<SimMountFrame> {
    match value.trim().to_ascii_lowercase().as_str() {
        "" | "jnow" | "of-date" | "ofdate" | "of_date" => Some(SimMountFrame::OfDate),
        "j2000" | "icrs" => Some(SimMountFrame::J2000),
        _ => None,
    }
}

/// The simulated mount's frame.
pub fn sim_mount_frame() -> SimMountFrame {
    #[cfg(test)]
    if let Some(frame) = *pinned_frame() {
        return frame;
    }
    config().mount_frame
}

#[cfg(test)]
fn pinned_frame() -> std::sync::MutexGuard<'static, Option<SimMountFrame>> {
    static PINNED: std::sync::Mutex<Option<SimMountFrame>> = std::sync::Mutex::new(None);
    PINNED.lock().unwrap_or_else(|p| p.into_inner())
}

/// Pins the simulated mount's frame for one test, over the environment, and
/// restores the previous pin when dropped. Hold the simulator singleton lock
/// alongside it: the frame is process-wide, like the simulated mount itself.
#[cfg(test)]
pub(crate) struct SimFrameGuard(Option<SimMountFrame>);

#[cfg(test)]
impl SimFrameGuard {
    pub(crate) fn pin(frame: SimMountFrame) -> Self {
        Self(pinned_frame().replace(frame))
    }
}

#[cfg(test)]
impl Drop for SimFrameGuard {
    fn drop(&mut self) {
        *pinned_frame() = self.0;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(vars: &[(&str, &str)]) -> SimConfig {
        let vars: Vec<(String, OsString)> = vars
            .iter()
            .map(|(name, value)| (name.to_string(), OsString::from(value)))
            .collect();
        SimConfig::read(|name| {
            vars.iter()
                .find(|(n, _)| n == name)
                .map(|(_, value)| value.clone())
        })
    }

    #[test]
    fn the_frame_names_parse_and_anything_else_is_refused() {
        assert_eq!(parse_mount_frame("jnow"), Some(SimMountFrame::OfDate));
        assert_eq!(parse_mount_frame(" J2000 "), Some(SimMountFrame::J2000));
        assert_eq!(parse_mount_frame(""), Some(SimMountFrame::OfDate));
        assert_eq!(parse_mount_frame("b1950"), None);
    }

    #[test]
    fn an_empty_environment_is_the_default_simulator() {
        let config = read(&[]);
        assert_eq!(config.camera_traits, SimCameraTraits::default());
        assert_eq!(config.night_cooling_c_per_hour, None);
        assert_eq!(config.focuser_steps_per_sec, None);
        assert_eq!(config.obstruction, None);
        assert_eq!(config.star_flux_scale, 1.0);
        assert_eq!(config.sky_flat_half_life_s, None);
        assert_eq!(config.slew_deg_per_sec, DEFAULT_SLEW_DEG_PER_SEC);
        assert_eq!(config.slew_start_lag_secs, 0.0);
        assert_eq!(config.replay, None);
        assert_eq!(config.faults, None);
        assert_eq!(config.fault_seed, None);
        assert_eq!(config.mount_frame, SimMountFrame::OfDate);
    }

    #[test]
    fn each_switch_reads_its_own_variable() {
        let config = read(&[
            (CAMERA_TRAITS, "dslr, no-cooler"),
            (NIGHT_COOLING, " 1.5 "),
            (FOCUSER_STEPS_PER_SEC, "400"),
            (OBSTRUCTION, "0.35"),
            (STAR_FLUX_SCALE, "0.05"),
            (SKY_FLAT_HALF_LIFE, "-120"),
            (SLEW_DEG_PER_SEC, "4"),
            (SLEW_START_LAG, "250"),
            (REPLAY, "/nights/m42"),
            (FAULTS, "camera.download:times=1:error"),
            (FAULT_SEED, "7"),
            (MOUNT_FRAME, "j2000"),
        ]);
        assert!(config.camera_traits.dslr && config.camera_traits.no_cooler);
        assert_eq!(config.night_cooling_c_per_hour, Some(1.5));
        assert_eq!(config.focuser_steps_per_sec, Some(400.0));
        assert_eq!(config.obstruction, Some(0.35));
        assert_eq!(config.star_flux_scale, 0.05);
        assert_eq!(config.sky_flat_half_life_s, Some(-120.0));
        assert_eq!(config.slew_deg_per_sec, 4.0);
        assert_eq!(config.slew_start_lag_secs, 0.25);
        assert_eq!(config.replay, Some(PathBuf::from("/nights/m42")));
        assert_eq!(
            config.faults.as_deref(),
            Some("camera.download:times=1:error")
        );
        assert_eq!(config.fault_seed, Some(7));
        assert_eq!(config.mount_frame, SimMountFrame::J2000);
    }

    #[test]
    fn an_unusable_value_keeps_the_default() {
        let config = read(&[
            (NIGHT_COOLING, "cold"),
            (FOCUSER_STEPS_PER_SEC, "-3"),
            (OBSTRUCTION, "0.95"),
            (STAR_FLUX_SCALE, "11"),
            (SKY_FLAT_HALF_LIFE, "0.5"),
            (SLEW_DEG_PER_SEC, "0"),
            (SLEW_START_LAG, "soon"),
            (FAULT_SEED, " 7"),
            (MOUNT_FRAME, "b1950"),
        ]);
        assert_eq!(config.night_cooling_c_per_hour, None);
        assert_eq!(config.focuser_steps_per_sec, None);
        assert_eq!(config.obstruction, None);
        assert_eq!(config.star_flux_scale, 1.0);
        assert_eq!(config.sky_flat_half_life_s, None);
        assert_eq!(config.slew_deg_per_sec, DEFAULT_SLEW_DEG_PER_SEC);
        assert_eq!(config.slew_start_lag_secs, 0.0);
        assert_eq!(config.fault_seed, None);
        assert_eq!(config.mount_frame, SimMountFrame::OfDate);
    }
}
