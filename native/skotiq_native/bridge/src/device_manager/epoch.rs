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
            crate::device::DriverType::Simulator => {
                match crate::simulator::config::sim_mount_frame() {
                    crate::simulator::config::SimMountFrame::OfDate => Self::OfDate,
                    crate::simulator::config::SimMountFrame::J2000 => Self::J2000,
                }
            }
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
