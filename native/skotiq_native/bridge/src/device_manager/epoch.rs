//! J2000 to mean-of-date ("JNOW") at the mount boundary.
//!
//! GOTO mounts mostly expect coordinates of date: ASCOM mounts default to
//! `equTopocentric`, the INDI `EQUATORIAL_EOD_COORD` property is JNOW by
//! definition, and native LX200-protocol mounts are JNOW. Sending raw J2000 to
//! a JNOW mount lands the GOTO about 22' off in 2026. The precession itself is
//! `skotiq_astro_math`.
//!
//! Direction policy: only coordinates SENT to the mount (slew / sync) are
//! converted. Coordinates READ from the mount stay in the mount's native
//! frame: the trigger monitor's hour angle (LST − RA of date) needs of-date
//! RA, and converting inputs alone keeps the mount's pointing model in one
//! frame.

use skotiq_astro_math::{julian_day, precess_date_to_j2000_hours, precess_j2000_to_date_hours};

/// Precess J2000.0 coordinates to mean-of-date **now**.
pub fn j2000_to_jnow(ra_hours: f64, dec_deg: f64) -> (f64, f64) {
    precess_j2000_to_date_hours(ra_hours, dec_deg, julian_day(&chrono::Utc::now()))
}

/// Precess mean-of-date coordinates **now** back to J2000.0.
pub fn jnow_to_j2000(ra_hours: f64, dec_deg: f64) -> (f64, f64) {
    precess_date_to_j2000_hours(ra_hours, dec_deg, julian_day(&chrono::Utc::now()))
}

/// The coordinate frame the SIMULATED mount keeps, accepts and reports.
///
/// Real GOTO mounts speak coordinates of date (see the module note), so the
/// device layer precesses what it sends to them and reads back of-date
/// positions.
///
/// The simulator is a JNow mount by default. `SKOTIQ_SIM_MOUNT_FRAME=j2000`
/// keeps raw J2000 for a run that needs catalog numbers to
/// round-trip through the mount unchanged.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SimMountFrame {
    /// Mean-of-date, like an ASCOM topocentric, INDI EOD, OnStep or LX200 mount.
    OfDate,
    /// Raw J2000: what is sent is what is stored and read back.
    J2000,
}

/// Environment switch for [`SimMountFrame`].
pub const SIM_MOUNT_FRAME_ENV: &str = "SKOTIQ_SIM_MOUNT_FRAME";

const FRAME_UNRESOLVED: u8 = 0;
const FRAME_OF_DATE: u8 = 1;
const FRAME_J2000: u8 = 2;

static SIM_MOUNT_FRAME: std::sync::atomic::AtomicU8 =
    std::sync::atomic::AtomicU8::new(FRAME_UNRESOLVED);

/// Parse the environment value; `None` for anything unrecognized.
fn parse_sim_mount_frame(value: &str) -> Option<SimMountFrame> {
    match value.trim().to_ascii_lowercase().as_str() {
        "" | "jnow" | "of-date" | "ofdate" | "of_date" => Some(SimMountFrame::OfDate),
        "j2000" | "icrs" => Some(SimMountFrame::J2000),
        _ => None,
    }
}

/// The simulated mount's frame, read once from [`SIM_MOUNT_FRAME_ENV`].
pub fn sim_mount_frame() -> SimMountFrame {
    use std::sync::atomic::Ordering;
    match SIM_MOUNT_FRAME.load(Ordering::Relaxed) {
        FRAME_OF_DATE => return SimMountFrame::OfDate,
        FRAME_J2000 => return SimMountFrame::J2000,
        _ => {}
    }
    let frame = match std::env::var(SIM_MOUNT_FRAME_ENV) {
        Err(_) => SimMountFrame::OfDate,
        Ok(value) => parse_sim_mount_frame(&value).unwrap_or_else(|| {
            // A typo must not quietly hand back a frame nobody asked for; say
            // so and keep the real-mount behaviour.
            tracing::error!(
                "{}={:?} is not a frame (use jnow or j2000); the simulated mount stays of-date",
                SIM_MOUNT_FRAME_ENV,
                value
            );
            SimMountFrame::OfDate
        }),
    };
    set_sim_mount_frame(frame);
    frame
}

/// Pin the simulated mount's frame, overriding the environment.
pub fn set_sim_mount_frame(frame: SimMountFrame) {
    let raw = match frame {
        SimMountFrame::OfDate => FRAME_OF_DATE,
        SimMountFrame::J2000 => FRAME_J2000,
    };
    SIM_MOUNT_FRAME.store(raw, std::sync::atomic::Ordering::Relaxed);
}

/// Pins the simulated mount's frame for one test and restores the previous
/// frame when dropped. Hold the simulator singleton lock alongside it: the
/// frame is process-wide, like the simulated mount itself.
#[cfg(test)]
pub(crate) struct SimFrameGuard(SimMountFrame);

#[cfg(test)]
impl SimFrameGuard {
    pub(crate) fn pin(frame: SimMountFrame) -> Self {
        let previous = sim_mount_frame();
        set_sim_mount_frame(frame);
        Self(previous)
    }
}

#[cfg(test)]
impl Drop for SimFrameGuard {
    fn drop(&mut self) {
        set_sim_mount_frame(self.0);
    }
}

const J2000_JD: f64 = 2_451_545.0;
const J2050_JD: f64 = 2_469_807.5;
/// Besselian 1950.0. Precession alone gives the FK5 mean place at that
/// equinox, within about an arcsecond of an FK4 B1950 catalog place.
const B1950_JD: f64 = 2_433_282.423_5;

/// The equatorial frame a mount takes and reports coordinates in.
///
/// The single decision behind the send path (`mount_slew`, `mount_sync`) and
/// the read-back comparison (`DeviceOps::mount_readback_frame`), so the two
/// cannot disagree. A mount's frame is [`DeviceManager::mount_frame`]: what its
/// ASCOM driver declares as `EquatorialSystem` at connect, otherwise
/// [`MountFrame::for_driver`].
///
/// [`DeviceManager::mount_frame`]: crate::device_manager::DeviceManager::mount_frame
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum MountFrame {
    /// Mean equator and equinox of the moment the coordinates are used.
    OfDate,
    /// A fixed mean equinox, as a Julian day.
    Equinox(f64),
}

impl MountFrame {
    pub const J2000: Self = Self::Equinox(J2000_JD);

    /// The frame of a mount whose driver has not said: of date for every real
    /// driver (INDI EOD, LX200-protocol, OnStep, iOptron), the simulator's
    /// configured frame for the simulator.
    pub fn for_driver(driver_type: crate::device::DriverType) -> Self {
        match driver_type {
            crate::device::DriverType::Simulator => match sim_mount_frame() {
                SimMountFrame::OfDate => Self::OfDate,
                SimMountFrame::J2000 => Self::J2000,
            },
            _ => Self::OfDate,
        }
    }

    /// The frame an ASCOM `EquatorialSystem` value names (`equTopocentric` 1,
    /// `equJ2000` 2, `equJ2050` 3, `equB1950` 4). `equOther` (0) and unknown
    /// values name no frame Skotiq can convert to.
    pub fn from_equatorial_system(value: i32) -> Option<Self> {
        match value {
            1 => Some(Self::OfDate),
            2 => Some(Self::J2000),
            3 => Some(Self::Equinox(J2050_JD)),
            4 => Some(Self::Equinox(B1950_JD)),
            _ => None,
        }
    }

    /// J2000 coordinates expressed in this frame.
    pub fn j2000_to_mount(self, ra_hours: f64, dec_deg: f64) -> (f64, f64) {
        match self {
            Self::OfDate => j2000_to_jnow(ra_hours, dec_deg),
            Self::Equinox(jd) if jd == J2000_JD => (ra_hours, dec_deg),
            Self::Equinox(jd) => precess_j2000_to_date_hours(ra_hours, dec_deg, jd),
        }
    }

    /// Coordinates in this frame expressed in J2000.
    pub fn mount_to_j2000(self, ra_hours: f64, dec_deg: f64) -> (f64, f64) {
        match self {
            Self::OfDate => jnow_to_j2000(ra_hours, dec_deg),
            Self::Equinox(jd) if jd == J2000_JD => (ra_hours, dec_deg),
            Self::Equinox(jd) => precess_date_to_j2000_hours(ra_hours, dec_deg, jd),
        }
    }
}

impl std::fmt::Display for MountFrame {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match *self {
            Self::OfDate => write!(f, "coordinates of date"),
            Self::Equinox(jd) if jd == J2000_JD => write!(f, "J2000 coordinates"),
            Self::Equinox(jd) if jd == J2050_JD => write!(f, "J2050 coordinates"),
            Self::Equinox(jd) if jd == B1950_JD => write!(f, "B1950 coordinates"),
            Self::Equinox(jd) => write!(f, "coordinates of equinox JD {jd}"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sim_frame_environment_values() {
        assert_eq!(parse_sim_mount_frame("jnow"), Some(SimMountFrame::OfDate));
        assert_eq!(parse_sim_mount_frame(" J2000 "), Some(SimMountFrame::J2000));
        assert_eq!(parse_sim_mount_frame(""), Some(SimMountFrame::OfDate));
        assert_eq!(parse_sim_mount_frame("b1950"), None);
    }

    /// What an ASCOM driver declares as `EquatorialSystem` decides the frame,
    /// and a J2000 mount gets catalog coordinates unchanged.
    #[test]
    fn the_declared_equatorial_system_names_the_frame() {
        assert_eq!(
            MountFrame::from_equatorial_system(1),
            Some(MountFrame::OfDate)
        );
        assert_eq!(
            MountFrame::from_equatorial_system(2),
            Some(MountFrame::J2000)
        );
        assert_eq!(MountFrame::from_equatorial_system(0), None);
        assert_eq!(MountFrame::from_equatorial_system(7), None);

        assert_eq!(
            MountFrame::J2000.j2000_to_mount(22.7892, 58.1324),
            (22.7892, 58.1324)
        );
        assert_eq!(
            MountFrame::J2000.mount_to_j2000(22.7892, 58.1324),
            (22.7892, 58.1324)
        );

        let j2050 = MountFrame::from_equatorial_system(3).expect("J2050");
        let (ra, dec) = j2050.j2000_to_mount(22.7892, 58.1324);
        assert!(
            (ra - 22.7892).abs() > 0.02,
            "50 years of precession moves RA"
        );
        let (ra_back, dec_back) = j2050.mount_to_j2000(ra, dec);
        assert!((ra_back - 22.7892).abs() < 1e-9 && (dec_back - 58.1324).abs() < 1e-9);
    }
}
