//! An Alpaca telescope as a mount driver.
//!
//! The client holds no state and takes no lock: every operation is its own
//! HTTP requests, so an abort or a status read never waits for another
//! operation of this mount.

use crate::{AlpacaError, AlpacaTelescope};
use async_trait::async_trait;
use skotiq_device::ascom::telescope::{
    self, unix_seconds_of_utc_date, utc_date, StatusCapabilities,
};
use skotiq_device::ascom::DriveRate;
use skotiq_device::{
    DeviceDriver, DriverError, GuideDirection, MountClock, MountDescription, MountDriver,
    MountReadings, MountSiteAbilities, MountSiteInfo, PierSide, TrackingRate, Vendor,
};
use std::sync::Arc;

/// A connected Alpaca telescope. A clone is the same mount.
#[derive(Clone)]
pub struct AlpacaMount {
    telescope: Arc<AlpacaTelescope>,
    id: String,
}

impl AlpacaMount {
    /// `telescope` is connected.
    pub fn new(telescope: AlpacaTelescope) -> Self {
        let id = format!(
            "alpaca:{}:telescope:{}",
            telescope.base_url(),
            telescope.device_number()
        );
        Self {
            telescope: Arc::new(telescope),
            id,
        }
    }

    pub fn telescope(&self) -> &AlpacaTelescope {
        &self.telescope
    }
}

impl std::fmt::Debug for AlpacaMount {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("AlpacaMount").field(&self.id).finish()
    }
}

fn tracking_rate(rate: DriveRate) -> TrackingRate {
    match rate {
        DriveRate::Sidereal => TrackingRate::Sidereal,
        DriveRate::Lunar => TrackingRate::Lunar,
        DriveRate::Solar => TrackingRate::Solar,
        DriveRate::King => TrackingRate::King,
    }
}

/// One optional reading: only its kind is kept, which tells a reading the
/// telescope does not have from one that failed.
fn reading<T>(read: Result<T, AlpacaError>) -> Result<T, DriverError> {
    read.map_err(DriverError::from)
}

/// Each member is its own request; `Altitude` and `Azimuth` answer apart.
#[async_trait]
impl telescope::TelescopeMembers for AlpacaMount {
    async fn coordinates(&self) -> Result<(f64, f64), DriverError> {
        let right_ascension = reading(self.telescope.right_ascension().await)?;
        let declination = reading(self.telescope.declination().await)?;
        Ok((right_ascension, declination))
    }

    async fn tracking(&self) -> Result<bool, DriverError> {
        reading(self.telescope.tracking().await)
    }

    async fn slewing(&self) -> Result<bool, DriverError> {
        reading(self.telescope.slewing().await)
    }

    async fn at_park(&self) -> Result<bool, DriverError> {
        reading(self.telescope.at_park().await)
    }

    async fn altitude_azimuth(&self) -> (Result<f64, DriverError>, Result<f64, DriverError>) {
        (
            reading(self.telescope.altitude().await),
            reading(self.telescope.azimuth().await),
        )
    }

    async fn side_of_pier(&self) -> Result<PierSide, DriverError> {
        reading(self.telescope.side_of_pier().await)
    }

    async fn sidereal_time(&self) -> Result<f64, DriverError> {
        reading(self.telescope.sidereal_time().await)
    }

    async fn at_home(&self) -> Result<bool, DriverError> {
        reading(self.telescope.at_home().await)
    }

    async fn status_capabilities(&self) -> (Result<(), DriverError>, StatusCapabilities) {
        match self.telescope.get_capabilities().await {
            Ok(caps) => (
                Ok(()),
                StatusCapabilities {
                    can_park: caps.can_park,
                    can_slew: caps.can_slew,
                    can_sync: caps.can_sync,
                    can_pulse_guide: caps.can_pulse_guide,
                },
            ),
            Err(e) => {
                let e = DriverError::from(e);
                tracing::warn!(
                    "Failed to read the Alpaca mount capabilities of {}: {}",
                    self.id,
                    e
                );
                (Err(e), StatusCapabilities::default())
            }
        }
    }

    /// The rate can be set when `TrackingRates` lists one.
    async fn tracking_rate(&self) -> (Result<TrackingRate, DriverError>, bool) {
        let can_set = !MountDriver::tracking_rates(self).await.is_empty();
        (reading(self.telescope.tracking_rate().await), can_set)
    }
}

#[async_trait]
impl DeviceDriver for AlpacaMount {
    fn id(&self) -> &str {
        &self.id
    }

    fn name(&self) -> &str {
        &self.id
    }

    fn vendor(&self) -> Vendor {
        Vendor::Ascom
    }

    /// A value of this type is a telescope that was connected;
    /// [`MountDriver::heartbeat`] asks the server whether it still is.
    fn is_connected(&self) -> bool {
        true
    }

    async fn connect(&mut self) -> Result<(), DriverError> {
        self.telescope.connect().await.map_err(DriverError::from)
    }

    async fn disconnect(&mut self) -> Result<(), DriverError> {
        self.telescope.disconnect().await.map_err(DriverError::from)
    }
}

#[async_trait]
impl MountDriver for AlpacaMount {
    /// One quick, unretried read. A server that does not answer is a mount
    /// that is not connected, not a failed probe.
    async fn heartbeat(&self) -> Result<bool, DriverError> {
        match self.telescope.heartbeat().await {
            Ok(rtt_ms) => {
                tracing::trace!("Alpaca mount {} heartbeat: {}ms RTT", self.id, rtt_ms);
                Ok(true)
            }
            Err(e) => {
                tracing::debug!("Alpaca mount {} heartbeat failed: {}", self.id, e);
                Ok(false)
            }
        }
    }

    async fn slew_to_coordinates(
        &mut self,
        ra_hours: f64,
        dec_degrees: f64,
    ) -> Result<(), DriverError> {
        self.telescope
            .slew_to_coordinates_async(ra_hours, dec_degrees)
            .await
            .map_err(DriverError::from)
    }

    async fn slew_to_alt_az(
        &mut self,
        altitude_deg: f64,
        azimuth_deg: f64,
    ) -> Result<(), DriverError> {
        self.telescope
            .slew_to_alt_az_async(altitude_deg, azimuth_deg)
            .await
            .map_err(DriverError::from)
    }

    async fn get_coordinates(&self) -> Result<(f64, f64), DriverError> {
        let ra = self
            .telescope
            .right_ascension()
            .await
            .map_err(DriverError::from)?;
        let dec = self
            .telescope
            .declination()
            .await
            .map_err(DriverError::from)?;
        Ok((ra, dec))
    }

    async fn sync_to_coordinates(
        &mut self,
        ra_hours: f64,
        dec_degrees: f64,
    ) -> Result<(), DriverError> {
        self.telescope
            .sync_to_coordinates(ra_hours, dec_degrees)
            .await
            .map_err(DriverError::from)
    }

    async fn park(&mut self) -> Result<(), DriverError> {
        self.telescope.park().await.map_err(DriverError::from)
    }

    async fn unpark(&mut self) -> Result<(), DriverError> {
        self.telescope.unpark().await.map_err(DriverError::from)
    }

    async fn is_slewing(&self) -> Result<bool, DriverError> {
        self.telescope.slewing().await.map_err(DriverError::from)
    }

    async fn is_parked(&self) -> Result<bool, DriverError> {
        self.telescope.at_park().await.map_err(DriverError::from)
    }

    async fn can_park(&self) -> Result<bool, DriverError> {
        self.telescope.can_park().await.map_err(DriverError::from)
    }

    async fn pulse_guide(
        &mut self,
        direction: GuideDirection,
        duration_ms: u32,
    ) -> Result<(), DriverError> {
        let direction = skotiq_device::ascom::telescope::guide_direction(direction);
        // `PulseGuide` takes a signed 32-bit count of milliseconds.
        let duration = i32::try_from(duration_ms).map_err(|_| {
            DriverError::InvalidParameter(format!(
                "Alpaca pulse_guide duration {}ms exceeds i32::MAX",
                duration_ms
            ))
        })?;
        self.telescope
            .pulse_guide(direction, duration)
            .await
            .map_err(DriverError::from)
    }

    async fn is_pulse_guiding(&self) -> Result<bool, DriverError> {
        self.telescope
            .is_pulse_guiding()
            .await
            .map_err(DriverError::from)
    }

    async fn abort_slew(&mut self) -> Result<(), DriverError> {
        self.telescope.abort_slew().await.map_err(DriverError::from)
    }

    async fn move_axis(&mut self, axis: i32, rate: f64) -> Result<(), DriverError> {
        self.telescope
            .move_axis(axis, rate)
            .await
            .map_err(DriverError::from)
    }

    async fn set_tracking(&mut self, enabled: bool) -> Result<(), DriverError> {
        self.telescope
            .set_tracking(enabled)
            .await
            .map_err(DriverError::from)
    }

    async fn get_tracking(&self) -> Result<bool, DriverError> {
        self.telescope.tracking().await.map_err(DriverError::from)
    }

    /// `DriveRates` has no custom rate: a custom rate is set as offsets.
    async fn set_tracking_rate(&mut self, rate: TrackingRate) -> Result<(), DriverError> {
        let rate = skotiq_device::ascom::telescope::drive_rate(rate)
            .map(DriveRate::from)
            .ok_or(DriverError::NotSupported)?;
        self.telescope
            .set_tracking_rate(rate)
            .await
            .map_err(DriverError::from)
    }

    async fn get_tracking_rate(&self) -> Result<TrackingRate, DriverError> {
        self.telescope
            .tracking_rate()
            .await
            .map_err(DriverError::from)
    }

    /// `TrackingRates` lists the rates `TrackingRate` takes.
    async fn tracking_rates(&self) -> Vec<TrackingRate> {
        self.telescope
            .tracking_rates()
            .await
            .unwrap_or_default()
            .into_iter()
            .map(tracking_rate)
            .collect()
    }

    async fn can_slew(&self) -> bool {
        self.telescope.can_slew().await.unwrap_or(false)
    }

    async fn can_sync(&self) -> bool {
        self.telescope.can_sync().await.unwrap_or(false)
    }

    async fn can_pulse_guide(&self) -> bool {
        self.telescope.can_pulse_guide().await.unwrap_or(false)
    }

    async fn pulse_guide_support(&self) -> skotiq_device::PulseGuideSupport {
        let rates = match (
            self.telescope.guide_rate_right_ascension().await,
            self.telescope.guide_rate_declination().await,
        ) {
            (Ok(ra), Ok(dec)) => Some((ra, dec)),
            _ => None,
        };
        skotiq_device::PulseGuideSupport {
            can_pulse_guide: self.telescope.can_pulse_guide().await.ok(),
            guide_rates_deg_per_sec: rates,
        }
    }

    async fn get_side_of_pier(&self) -> Result<PierSide, DriverError> {
        self.telescope
            .side_of_pier()
            .await
            .map_err(DriverError::from)
    }

    async fn destination_side_of_pier(&self, ra: f64, dec: f64) -> Result<PierSide, DriverError> {
        self.telescope
            .destination_side_of_pier(ra, dec)
            .await
            .map_err(DriverError::from)
    }

    async fn get_alt_az(&self) -> Result<(f64, f64), DriverError> {
        let altitude = self.telescope.altitude().await.map_err(DriverError::from)?;
        let azimuth = self.telescope.azimuth().await.map_err(DriverError::from)?;
        Ok((altitude, azimuth))
    }

    async fn get_sidereal_time(&self) -> Result<f64, DriverError> {
        self.telescope
            .sidereal_time()
            .await
            .map_err(DriverError::from)
    }

    async fn status(&self) -> Result<MountReadings, DriverError> {
        telescope::readings(self).await
    }

    async fn get_site(&self) -> Result<MountSiteInfo, DriverError> {
        let latitude_deg = self
            .telescope
            .site_latitude()
            .await
            .map_err(DriverError::from)?;
        let longitude_deg = self
            .telescope
            .site_longitude()
            .await
            .map_err(DriverError::from)?;
        Ok(MountSiteInfo {
            latitude_deg,
            longitude_deg,
            elevation_m: self.telescope.site_elevation().await.ok(),
        })
    }

    async fn set_site(&mut self, site: MountSiteInfo) -> Result<(), DriverError> {
        self.telescope
            .set_site_latitude(site.latitude_deg)
            .await
            .map_err(DriverError::from)?;
        self.telescope
            .set_site_longitude(site.longitude_deg)
            .await
            .map_err(DriverError::from)?;
        if let Some(elevation) = site.elevation_m {
            if let Err(e) = self.telescope.set_site_elevation(elevation).await {
                tracing::warn!(
                    "Mount {} accepted lat/lon but refused elevation: {}",
                    self.id,
                    e
                );
            }
        }
        Ok(())
    }

    async fn get_clock(&self) -> Result<MountClock, DriverError> {
        let iso = self.telescope.utc_date().await.map_err(DriverError::from)?;
        Ok(telescope::clock(unix_seconds_of_utc_date(&iso)?))
    }

    async fn set_clock(&mut self, clock: MountClock) -> Result<(), DriverError> {
        self.telescope
            .set_utc_date(&utc_date(clock.utc_unix_seconds)?)
            .await
            .map_err(DriverError::from)
    }

    async fn site_abilities(&self) -> Result<MountSiteAbilities, DriverError> {
        Ok(telescope::SITE_ABILITIES)
    }

    async fn can_find_home(&self) -> Result<bool, DriverError> {
        self.telescope
            .can_find_home()
            .await
            .map_err(DriverError::from)
    }

    /// Every `CanXxx` member is optional: a server answers `NotImplemented`
    /// for a feature the mount lacks, so an unanswered one reads as absent.
    /// ASCOM has no pulse length limits and no axis count. The move rates are
    /// the `AxisRates` of the axes that can move.
    async fn describe(&self) -> MountDescription {
        let mount = &self.telescope;
        let can_move = [
            matches!(mount.can_move_axis(0).await, Ok(true)),
            matches!(mount.can_move_axis(1).await, Ok(true)),
        ];
        let rates_of = |axis: i32| async move {
            if can_move[axis as usize] {
                mount.axis_rates_for_axis(axis).await.ok()
            } else {
                None
            }
        };
        let move_rates = telescope::move_rates_of_axes(rates_of(0).await, rates_of(1).await);
        MountDescription {
            can_slew: mount.can_slew().await.unwrap_or(false),
            can_slew_async: mount.can_slew_async().await.unwrap_or(false),
            can_sync: mount.can_sync().await.unwrap_or(false),
            can_park: mount.can_park().await.unwrap_or(false),
            can_unpark: mount.can_unpark().await.unwrap_or(false),
            can_set_park: mount.can_set_park().await.unwrap_or(false),
            can_find_home: mount.can_find_home().await.unwrap_or(false),
            can_pulse_guide: mount.can_pulse_guide().await.unwrap_or(false),
            can_set_tracking: mount.can_set_tracking().await.unwrap_or(false),
            tracking_rates: self.tracking_rates().await,
            // The status reads the same member: both say the same thing.
            can_get_side_of_pier: mount.side_of_pier().await.is_ok(),
            // An unreadable AlignmentMode is not taken for equatorial.
            is_equatorial: mount
                .alignment_mode()
                .await
                .is_ok_and(|mode| crate::AlignmentMode::from(mode).is_equatorial()),
            can_abort_slew: true,
            can_move_axis: can_move[0] || can_move[1],
            axis_count: 2,
            move_rates,
            ..MountDescription::default()
        }
    }

    async fn find_home(&mut self) -> Result<(), DriverError> {
        self.telescope.find_home().await.map_err(DriverError::from)
    }

    async fn at_home(&self) -> Result<bool, DriverError> {
        self.telescope.at_home().await.map_err(DriverError::from)
    }

    async fn can_set_park(&self) -> Result<bool, DriverError> {
        self.telescope
            .can_set_park()
            .await
            .map_err(DriverError::from)
    }

    async fn set_park(&mut self) -> Result<(), DriverError> {
        self.telescope.set_park().await.map_err(DriverError::from)
    }
}
