//! `ITelescope` rules both transports share.

use crate::ascom::AxisRate;
use crate::mount::Reading;
use crate::{
    DriverError, GuideDirection, MountClock, MountReadings, MountSiteAbilities, MoveRate, PierSide,
    TrackingRate,
};
use async_trait::async_trait;

/// The `ITelescope` members a status read uses, in the transport's own calls.
#[async_trait]
pub trait TelescopeMembers: Send + Sync {
    /// `RightAscension` and `Declination`.
    async fn coordinates(&self) -> Result<(f64, f64), DriverError>;
    async fn tracking(&self) -> Result<bool, DriverError>;
    async fn slewing(&self) -> Result<bool, DriverError>;
    async fn at_park(&self) -> Result<bool, DriverError>;
    /// `Altitude` and `Azimuth`. A transport that reads the two together
    /// fails both when the read fails.
    async fn altitude_azimuth(&self) -> (Reading<f64>, Reading<f64>);
    async fn side_of_pier(&self) -> Reading<PierSide>;
    async fn sidereal_time(&self) -> Reading<f64>;
    async fn at_home(&self) -> Reading<bool>;
    /// `CanPark`, `CanSlew`, `CanSync` and `CanPulseGuide`, and whether they
    /// were answered.
    async fn status_capabilities(&self) -> (Reading<()>, StatusCapabilities);
    /// `TrackingRate`, and whether the rate can be set.
    async fn tracking_rate(&self) -> (Reading<TrackingRate>, bool);
}

/// The `Can*` members a status carries. A read that was not answered leaves
/// them `false`.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct StatusCapabilities {
    pub can_park: bool,
    pub can_slew: bool,
    pub can_sync: bool,
    pub can_pulse_guide: bool,
}

/// One status read. The position, tracking, slewing and park state are
/// required: a mount that cannot say them has no status. The rest is read
/// whatever each answers.
pub async fn readings(mount: &dyn TelescopeMembers) -> Result<MountReadings, DriverError> {
    let (right_ascension, declination) = mount.coordinates().await?;
    let tracking = mount.tracking().await?;
    let slewing = mount.slewing().await?;
    let parked = mount.at_park().await?;
    let (altitude, azimuth) = mount.altitude_azimuth().await;
    let side_of_pier = mount.side_of_pier().await;
    let sidereal_time = mount.sidereal_time().await;
    let at_home = mount.at_home().await;
    let (capabilities, caps) = mount.status_capabilities().await;
    let (tracking_rate, can_set_tracking_rate) = mount.tracking_rate().await;
    Ok(MountReadings {
        right_ascension,
        declination,
        tracking,
        slewing,
        parked: Some(parked),
        at_home,
        side_of_pier,
        altitude,
        azimuth,
        sidereal_time,
        tracking_rate,
        capabilities,
        can_park: caps.can_park,
        can_slew: caps.can_slew,
        can_sync: caps.can_sync,
        can_pulse_guide: caps.can_pulse_guide,
        can_set_tracking_rate,
    })
}

/// `ITelescope` has the site and the clock as members.
pub const SITE_ABILITIES: MountSiteAbilities = MountSiteAbilities {
    can_read_site: true,
    can_write_site: true,
    can_read_time: true,
    can_write_time: true,
};

/// The mount's clock from its `UTCDate`: UTC, with no offset of its own.
pub fn clock(utc_unix_seconds: i64) -> MountClock {
    MountClock {
        utc_unix_seconds,
        utc_offset_hours: 0.0,
    }
}

/// An ASCOM `UTCDate` value as Alpaca carries it: ISO 8601 in UTC with a
/// `Z` suffix.
pub fn utc_date(unix_seconds: i64) -> Result<String, DriverError> {
    chrono::DateTime::from_timestamp(unix_seconds, 0)
        .map(|utc| utc.to_rfc3339_opts(chrono::SecondsFormat::Millis, true))
        .ok_or_else(|| DriverError::InvalidParameter(format!("{unix_seconds} is not a UTC time")))
}

/// Seconds since the Unix epoch of an ASCOM `UTCDate` value.
pub fn unix_seconds_of_utc_date(iso: &str) -> Result<i64, DriverError> {
    chrono::DateTime::parse_from_rfc3339(iso)
        .map(|d| d.timestamp())
        .or_else(|_| {
            chrono::NaiveDateTime::parse_from_str(iso, "%Y-%m-%dT%H:%M:%S%.f")
                .map(|d| d.and_utc().timestamp())
        })
        .map_err(|e| DriverError::Unknown(format!("Unparseable Alpaca utcdate {iso:?}: {e}")))
}

/// The `GuideDirections` number of a guide pulse's direction.
pub fn guide_direction(direction: GuideDirection) -> i32 {
    match direction {
        GuideDirection::North => 0,
        GuideDirection::South => 1,
        GuideDirection::East => 2,
        GuideDirection::West => 3,
    }
}

/// The `DriveRates` number of a tracking rate. `DriveRates` has no custom
/// rate (a custom rate is set as RA and Dec offsets): `None`.
pub fn drive_rate(rate: TrackingRate) -> Option<i32> {
    match rate {
        TrackingRate::Sidereal => Some(0),
        TrackingRate::Lunar => Some(1),
        TrackingRate::Solar => Some(2),
        TrackingRate::King => Some(3),
        TrackingRate::Custom => None,
    }
}

/// The move rates of a mount from the `AxisRates` of its two axes: the
/// speeds both axes take. An axis that cannot move or reports nothing usable
/// is `None` and leaves the other axis's rates; both `None` is no rates. A
/// range that is not finite or never faster than zero is dropped.
pub fn move_rates_of_axes(
    primary: Option<Vec<AxisRate>>,
    secondary: Option<Vec<AxisRate>>,
) -> Vec<MoveRate> {
    let usable = |rates: Option<Vec<AxisRate>>| {
        let rates: Vec<(f64, f64)> = rates?
            .into_iter()
            .filter(|r| r.minimum.is_finite() && r.maximum.is_finite())
            .map(|r| (r.minimum.max(0.0), r.maximum))
            .filter(|&(min, max)| max > 0.0 && min <= max)
            .collect();
        (!rates.is_empty()).then_some(rates)
    };
    let ranges = match (usable(primary), usable(secondary)) {
        (Some(a), Some(b)) => a
            .iter()
            .flat_map(|&(a_min, a_max)| {
                b.iter().filter_map(move |&(b_min, b_max)| {
                    let (min, max) = (a_min.max(b_min), a_max.min(b_max));
                    (max > 0.0 && min <= max).then_some((min, max))
                })
            })
            .collect(),
        (Some(only), None) | (None, Some(only)) => only,
        (None, None) => Vec::new(),
    };
    let mut ranges = ranges;
    ranges.sort_by(|a, b| a.1.total_cmp(&b.1).then(a.0.total_cmp(&b.0)));
    ranges.dedup();
    ranges
        .into_iter()
        .map(|(min, max)| MoveRate {
            label: None,
            min_deg_s: Some(min),
            max_deg_s: Some(max),
            index: None,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rate(minimum: f64, maximum: f64) -> AxisRate {
        AxisRate { minimum, maximum }
    }

    fn ranges(rates: &[MoveRate]) -> Vec<(f64, f64)> {
        rates
            .iter()
            .map(|r| (r.min_deg_s.unwrap(), r.max_deg_s.unwrap()))
            .collect()
    }

    #[test]
    fn both_axes_give_the_speeds_both_take() {
        let rates = move_rates_of_axes(
            Some(vec![rate(0.0, 4.0)]),
            Some(vec![rate(0.0, 3.0), rate(5.0, 6.0)]),
        );
        assert_eq!(ranges(&rates), vec![(0.0, 3.0)]);
        assert!(rates.iter().all(|r| r.label.is_none() && r.index.is_none()));
    }

    #[test]
    fn an_axis_that_reports_nothing_leaves_the_other() {
        let rates = move_rates_of_axes(Some(vec![rate(0.0, 4.0)]), Some(vec![]));
        assert_eq!(ranges(&rates), vec![(0.0, 4.0)]);
        let rates = move_rates_of_axes(None, Some(vec![rate(0.5, 2.0), rate(0.0, 0.1)]));
        assert_eq!(ranges(&rates), vec![(0.0, 0.1), (0.5, 2.0)]);
    }

    /// A driver with fixed speeds reports each as Minimum == Maximum on both
    /// axes; every one of them stays a rate.
    #[test]
    fn fixed_speeds_on_both_axes_stay_rates() {
        let fixed = || {
            Some(vec![
                rate(0.0042, 0.0042),
                rate(0.067, 0.067),
                rate(2.0, 2.0),
            ])
        };
        let speeds: Vec<_> = move_rates_of_axes(fixed(), fixed())
            .into_iter()
            .map(|r| (r.min_deg_s, r.max_deg_s))
            .collect();
        assert_eq!(
            speeds,
            vec![
                (Some(0.0042), Some(0.0042)),
                (Some(0.067), Some(0.067)),
                (Some(2.0), Some(2.0)),
            ]
        );
    }

    #[test]
    fn nothing_reported_is_no_rates_and_bad_ranges_are_dropped() {
        assert!(move_rates_of_axes(None, None).is_empty());
        let rates = move_rates_of_axes(
            Some(vec![
                rate(f64::NAN, 2.0),
                rate(0.0, f64::INFINITY),
                rate(0.0, 0.0),
                rate(3.0, 1.0),
            ]),
            None,
        );
        assert!(rates.is_empty());
    }

    #[test]
    fn a_utc_date_is_iso_8601_in_utc_and_reads_back() {
        let unix = 1_794_452_400;
        let iso = utc_date(unix).expect("in range");
        assert_eq!(iso, "2026-11-12T03:00:00.000Z");
        assert_eq!(unix_seconds_of_utc_date(&iso).expect("parse"), unix);
        assert_eq!(
            unix_seconds_of_utc_date("2026-11-12T03:00:00.0000000").expect("no zone"),
            unix
        );
        assert!(utc_date(i64::MAX).is_err());
    }
}
