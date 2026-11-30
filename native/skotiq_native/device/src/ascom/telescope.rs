//! `ITelescope` rules both transports share.

use crate::mount::Reading;
use crate::{
    DriverError, GuideDirection, MountClock, MountReadings, MountSiteAbilities, PierSide,
    TrackingRate,
};
use async_trait::async_trait;
use std::time::Duration;
use tokio::time::Instant;

/// How long past its nominal end a guide pulse may still read as running
/// before the wait for it gives up.
const PULSE_END_GRACE: Duration = Duration::from_secs(2);
const PULSE_END_POLL: Duration = Duration::from_millis(50);

/// Waits until a guide pulse the driver accepted at `started` is over.
///
/// An ITelescopeV4 driver returns from `PulseGuide` at once and reports the
/// pulse through `IsPulseGuiding`; older drivers often return when the pulse
/// ends. Either way the caller gets control back once the mount has stopped
/// correcting, so the next pulse or guide frame does not overlap this one
/// (NINA's direct guider waits the same way). A driver that cannot report
/// `IsPulseGuiding` is taken to be done when the pulse's length has passed.
///
/// A pulse still reported after the grace period is a
/// [`DriverError::Timeout`] whose text is the whole sentence.
pub async fn wait_for_pulse_end<F, Fut, E>(
    started: Instant,
    duration_ms: u32,
    mut is_pulse_guiding: F,
) -> Result<(), DriverError>
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = Result<bool, E>>,
{
    let nominal_end = started + Duration::from_millis(u64::from(duration_ms));
    tokio::time::sleep_until(nominal_end).await;
    let deadline = nominal_end + PULSE_END_GRACE;
    loop {
        match is_pulse_guiding().await {
            Ok(false) => return Ok(()),
            Ok(true) if Instant::now() >= deadline => {
                return Err(DriverError::Timeout(format!(
                    "the mount still reports a guide pulse {:.1} s after a {} ms pulse \
                     should have ended",
                    PULSE_END_GRACE.as_secs_f64(),
                    duration_ms
                )))
            }
            Ok(true) => tokio::time::sleep(PULSE_END_POLL).await,
            Err(_) => return Ok(()),
        }
    }
}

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

#[cfg(test)]
mod tests {
    use super::*;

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
