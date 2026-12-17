//! Mount vocabulary.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum TrackingRate {
    Sidereal = 0,
    Lunar = 1,
    Solar = 2,
    King = 3,
    Custom = 4,
}

impl TrackingRate {
    /// Every rate, in this order.
    pub const ALL: [TrackingRate; 5] = [
        TrackingRate::Sidereal,
        TrackingRate::Lunar,
        TrackingRate::Solar,
        TrackingRate::King,
        TrackingRate::Custom,
    ];

    /// The rate `mount_set_tracking_rate` takes as `wire` (ASCOM
    /// `DriveRates`, with 4 for a custom rate).
    pub fn from_wire(wire: i32) -> Option<Self> {
        Some(match wire {
            0 => Self::Sidereal,
            1 => Self::Lunar,
            2 => Self::Solar,
            3 => Self::King,
            4 => Self::Custom,
            _ => return None,
        })
    }

    /// [`Self::from_wire`] the other way; `None` for a custom rate, which
    /// has no value to set it back with.
    pub fn to_wire(self) -> Option<i32> {
        match self {
            Self::Custom => None,
            rate => Some(rate as i32),
        }
    }
}

/// The ASCOM `DriveRates` numbering. A number outside it is a rate the
/// driver has but `DriveRates` does not name: custom.
impl From<i32> for TrackingRate {
    fn from(value: i32) -> Self {
        match value {
            0 => TrackingRate::Sidereal,
            1 => TrackingRate::Lunar,
            2 => TrackingRate::Solar,
            3 => TrackingRate::King,
            _ => TrackingRate::Custom,
        }
    }
}

/// Where the mount believes it is standing.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MountSiteInfo {
    /// Degrees north, negative south.
    pub latitude_deg: f64,
    /// Degrees EAST of Greenwich, negative west. Note that the LX200 wire
    /// format is west-positive; drivers convert, callers never see that.
    pub longitude_deg: f64,
    /// Meters above sea level, when the protocol carries it.
    pub elevation_m: Option<f64>,
}

/// Reads the observing site the application holds, at the moment a driver
/// needs it. A mount that keeps no site of its own points with this one.
pub type SiteSource = std::sync::Arc<dyn Fn() -> Option<MountSiteInfo> + Send + Sync>;

/// What the mount believes the time is.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MountClock {
    /// Seconds since the Unix epoch, UTC.
    pub utc_unix_seconds: i64,
    /// Hours EAST of UTC, in the ordinary sense: US Eastern Standard is -5.0.
    pub utc_offset_hours: f64,
}

/// Side of the pier of a German equatorial mount, in the ASCOM sense: `East`
/// is the normal state for a target west of the meridian. The numbers are
/// ASCOM's `PierSide`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum PierSide {
    East = 0,
    West = 1,
    Unknown = -1,
}

impl From<i32> for PierSide {
    fn from(value: i32) -> Self {
        match value {
            0 => PierSide::East,
            1 => PierSide::West,
            _ => PierSide::Unknown,
        }
    }
}

impl std::fmt::Display for PierSide {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PierSide::East => write!(f, "East"),
            PierSide::West => write!(f, "West"),
            PierSide::Unknown => write!(f, "Unknown"),
        }
    }
}

/// One optional reading of a mount: `Err(NotSupported)` when the mount has
/// no such reading, any other error when the read failed.
pub type Reading<T> = Result<T, crate::DriverError>;

/// What a mount reports in one status read.
#[derive(Debug)]
pub struct MountReadings {
    /// Hours, in the mount's own frame.
    pub right_ascension: f64,
    /// Degrees, in the mount's own frame.
    pub declination: f64,
    pub tracking: bool,
    pub slewing: bool,
    /// `None` for a mount with no park state.
    pub parked: Option<bool>,
    pub at_home: Reading<bool>,
    /// `Ok(Unknown)` reads as a mount that does not report its pier side.
    pub side_of_pier: Reading<PierSide>,
    /// Degrees above the horizon.
    pub altitude: Reading<f64>,
    /// Degrees, north through east.
    pub azimuth: Reading<f64>,
    /// Local apparent sidereal time in hours.
    pub sidereal_time: Reading<f64>,
    pub tracking_rate: Reading<TrackingRate>,
    /// Whether the four `can_*` below were read. A failed read leaves them
    /// `false`, which is then not an answer.
    pub capabilities: Reading<()>,
    pub can_park: bool,
    pub can_slew: bool,
    pub can_sync: bool,
    pub can_pulse_guide: bool,
    pub can_set_tracking_rate: bool,
}

/// What a connected mount can do: what holds for the connection, as opposed
/// to its state now.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct MountDescription {
    pub can_slew: bool,
    pub can_slew_async: bool,
    pub can_sync: bool,
    pub can_park: bool,
    pub can_unpark: bool,
    /// Whether the current position can be stored as the park position.
    pub can_set_park: bool,
    pub can_find_home: bool,
    pub can_pulse_guide: bool,
    /// Whether tracking can be switched on and off.
    pub can_set_tracking: bool,
    /// The rates [`crate::MountDriver::set_tracking_rate`] takes; empty when
    /// the rate cannot be set.
    pub tracking_rates: Vec<TrackingRate>,
    pub can_get_side_of_pier: bool,
    pub is_equatorial: bool,
    pub supports_alt_az: bool,
    pub can_abort_slew: bool,
    pub can_move_axis: bool,
    pub axis_count: u32,
    /// The rates the mount reports for moving an axis by hand, slowest
    /// first; empty when it reports none.
    pub move_rates: Vec<MoveRate>,
    /// The guide pulse lengths the mount accepts, in milliseconds, when it
    /// publishes them.
    pub min_pulse_guide_ms: Option<f64>,
    pub max_pulse_guide_ms: Option<f64>,
}

/// One rate a mount reports for [`crate::MountDriver::move_axis`]: a range
/// of speeds (ASCOM `AxisRates`) or one fixed speed the driver names (an INDI
/// `TELESCOPE_SLEW_RATE` switch). A speed the driver does not state is
/// `None`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct MoveRate {
    /// The driver's own name for the rate.
    pub label: Option<String>,
    /// Degrees per second.
    pub min_deg_s: Option<f64>,
    /// Degrees per second.
    pub max_deg_s: Option<f64>,
    /// The position of a fixed rate in the driver's list, which
    /// [`crate::MountDriver::select_move_rate`] takes.
    pub index: Option<u32>,
}

/// Which of site and clock a mount lets a driver read and write.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MountSiteAbilities {
    pub can_read_site: bool,
    pub can_write_site: bool,
    pub can_read_time: bool,
    pub can_write_time: bool,
}

/// What a mount says about guide pulses, each part `None` when it cannot
/// say.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct PulseGuideSupport {
    /// ASCOM `CanPulseGuide`.
    pub can_pulse_guide: Option<bool>,
    /// ASCOM `GuideRateRightAscension` and `GuideRateDeclination`, in degrees
    /// per second.
    pub guide_rates_deg_per_sec: Option<(f64, f64)>,
}

/// Sidereal rate in degrees per second.
const SIDEREAL_DEG_PER_SEC: f64 = 15.041 / 3600.0;

impl PulseGuideSupport {
    /// The ASCOM default guide rate on both axes: half sidereal.
    pub const HALF_SIDEREAL_DEG_PER_SEC: f64 = 0.5 * SIDEREAL_DEG_PER_SEC;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum GuideDirection {
    North,
    South,
    East,
    West,
}

#[cfg(test)]
mod all_list_tests {
    #[test]
    fn all_names_every_variant() {
        skotiq_wire_fixtures::assert_lists_every_variant!(
            super::TrackingRate::ALL,
            [
                super::TrackingRate::Sidereal,
                super::TrackingRate::Lunar,
                super::TrackingRate::Solar,
                super::TrackingRate::King,
                super::TrackingRate::Custom
            ]
        );
    }
}
