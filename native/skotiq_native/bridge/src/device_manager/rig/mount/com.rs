//! An ASCOM telescope over COM as a [`MountDriver`], for [`super::driver::DriverMount`].
//!
//! A clone is the same mount. The wrapper sits behind one lock shared by
//! every clone: a command takes it for writing and a read for reading, for
//! the whole of the operation, so a read issued while a blocking COM command
//! runs (a synchronous `Park`) waits here, with no timeout running, instead of
//! timing out in the worker's queue and counting as a failed read. `FindHome`
//! and `SetPark` take it for reading: status reads are not locked out for the
//! length of a home. Each wrapper call is one command on the STA worker.

use crate::ascom_wrapper::mount::AscomMountWrapper;
use crate::device_manager::error::DeviceOpError;
use crate::device_manager::ops::mount::site::{ole_to_unix_seconds, unix_seconds_to_ole};
use crate::device_manager::rig::Exclusive;
use async_trait::async_trait;
use skotiq_device::ascom::telescope;
use skotiq_device::ascom::telescope::StatusCapabilities;
use skotiq_device::{
    DeviceDriver, DriverError, FailureKind, GuideDirection, MountClock, MountDescription,
    MountDriver, MountReadings, MountSiteAbilities, MountSiteInfo, PierSide, TrackingRate, Vendor,
};
use std::sync::Arc;
use std::time::Duration;
use tokio::time::Instant;

/// How long an accepted `Unpark` may take to show in `AtPark`.
const UNPARK_SETTLE: Duration = Duration::from_secs(15);
const UNPARK_POLL: Duration = Duration::from_millis(100);

#[derive(Clone)]
pub(crate) struct ComMountDriver(Arc<Shared>);

struct Shared {
    device_id: String,
    mount: Exclusive<AscomMountWrapper>,
}

impl ComMountDriver {
    pub(crate) fn new(device_id: &str, mount: AscomMountWrapper) -> Self {
        Self(Arc::new(Shared {
            device_id: device_id.to_string(),
            mount: Exclusive::new(mount),
        }))
    }

    fn device_id(&self) -> &str {
        &self.0.device_id
    }

    /// A failure in the words the operator reads, carried through the driver
    /// trait unchanged.
    fn hardware(&self, detail: String) -> DriverError {
        DeviceOpError::hardware(Some(self.device_id().to_string()), detail).into()
    }
}

impl std::fmt::Debug for ComMountDriver {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("ComMountDriver")
            .field(&self.0.device_id)
            .finish()
    }
}

#[async_trait]
impl DeviceDriver for ComMountDriver {
    fn id(&self) -> &str {
        self.device_id()
    }

    fn name(&self) -> &str {
        self.device_id()
    }

    fn vendor(&self) -> Vendor {
        Vendor::Ascom
    }

    /// A value of this type is a mount that was connected;
    /// [`MountDriver::heartbeat`] asks the driver whether it still answers.
    fn is_connected(&self) -> bool {
        true
    }

    async fn connect(&mut self) -> Result<(), DriverError> {
        self.0.mount.write().await.connect().await
    }

    async fn disconnect(&mut self) -> Result<(), DriverError> {
        self.0.mount.write().await.disconnect().await
    }
}

#[async_trait]
impl MountDriver for ComMountDriver {
    /// A light COM command through the worker, so the answer says the mount
    /// responds and not merely that a flag is set. A failed read is a mount
    /// that does not answer.
    async fn heartbeat(&self) -> Result<bool, DriverError> {
        match self.0.mount.read().await.get_tracking().await {
            Ok(_) => {
                tracing::trace!("ASCOM mount {} heartbeat: healthy", self.device_id());
                Ok(true)
            }
            Err(e) => {
                tracing::debug!("ASCOM mount {} heartbeat failed: {:?}", self.device_id(), e);
                Ok(false)
            }
        }
    }

    async fn slew_to_coordinates(&mut self, ra: f64, dec: f64) -> Result<(), DriverError> {
        self.0
            .mount
            .write()
            .await
            .slew_to_coordinates(ra, dec)
            .await
    }

    async fn slew_to_alt_az(&mut self, altitude: f64, azimuth: f64) -> Result<(), DriverError> {
        self.0
            .mount
            .write()
            .await
            .slew_to_alt_az(altitude, azimuth)
            .await
    }

    async fn get_coordinates(&self) -> Result<(f64, f64), DriverError> {
        self.0.mount.read().await.get_coordinates().await
    }

    async fn sync_to_coordinates(&mut self, ra: f64, dec: f64) -> Result<(), DriverError> {
        self.0
            .mount
            .write()
            .await
            .sync_to_coordinates(ra, dec)
            .await
    }

    async fn park(&mut self) -> Result<(), DriverError> {
        self.0.mount.write().await.park().await
    }

    /// Returns once `AtPark` reads false: a goto sent right after must not
    /// meet a mount that still says it is parked.
    async fn unpark(&mut self) -> Result<(), DriverError> {
        let device_id = self.device_id().to_string();
        let mut mount = self.0.mount.write().await;
        mount.unpark().await?;
        let deadline = Instant::now() + UNPARK_SETTLE;
        loop {
            match mount.is_parked().await {
                Ok(false) => return Ok(()),
                Ok(true) => {}
                Err(error) => {
                    return Err(self.hardware(format!(
                        "ASCOM mount {device_id} accepted Unpark but its parked-state readback \
                         failed: {error}"
                    )));
                }
            }
            if Instant::now() >= deadline {
                return Err(self.hardware(format!(
                    "ASCOM mount {device_id} did not report unparked within 15s"
                )));
            }
            tokio::time::sleep(UNPARK_POLL).await;
        }
    }

    async fn is_slewing(&self) -> Result<bool, DriverError> {
        self.0.mount.read().await.is_slewing().await
    }

    async fn is_parked(&self) -> Result<bool, DriverError> {
        self.0.mount.read().await.is_parked().await
    }

    async fn pulse_guide(
        &mut self,
        direction: GuideDirection,
        duration_ms: u32,
    ) -> Result<(), DriverError> {
        self.0
            .mount
            .write()
            .await
            .pulse_guide(direction, duration_ms)
            .await
    }

    async fn is_pulse_guiding(&self) -> Result<bool, DriverError> {
        self.0.mount.read().await.is_pulse_guiding().await
    }

    async fn abort_slew(&mut self) -> Result<(), DriverError> {
        self.0.mount.write().await.abort_slew().await
    }

    async fn move_axis(&mut self, axis: i32, rate: f64) -> Result<(), DriverError> {
        self.0.mount.write().await.move_axis(axis, rate).await
    }

    async fn set_tracking(&mut self, enabled: bool) -> Result<(), DriverError> {
        self.0.mount.write().await.set_tracking(enabled).await
    }

    async fn get_tracking(&self) -> Result<bool, DriverError> {
        self.0.mount.read().await.get_tracking().await
    }

    async fn set_tracking_rate(&mut self, rate: TrackingRate) -> Result<(), DriverError> {
        self.0.mount.write().await.set_tracking_rate(rate).await
    }

    async fn get_tracking_rate(&self) -> Result<TrackingRate, DriverError> {
        self.0.mount.read().await.get_tracking_rate().await
    }

    async fn can_slew(&self) -> bool {
        true
    }

    async fn can_sync(&self) -> bool {
        true
    }

    async fn can_pulse_guide(&self) -> bool {
        true
    }

    async fn pulse_guide_support(&self) -> skotiq_device::PulseGuideSupport {
        self.0.mount.read().await.pulse_guide_support().await
    }

    async fn get_side_of_pier(&self) -> Result<PierSide, DriverError> {
        self.0.mount.read().await.get_side_of_pier().await
    }

    async fn destination_side_of_pier(&self, ra: f64, dec: f64) -> Result<PierSide, DriverError> {
        self.0
            .mount
            .read()
            .await
            .destination_side_of_pier(ra, dec)
            .await
    }

    async fn get_alt_az(&self) -> Result<(f64, f64), DriverError> {
        self.0.mount.read().await.get_alt_az().await
    }

    async fn get_sidereal_time(&self) -> Result<f64, DriverError> {
        self.0.mount.read().await.get_sidereal_time().await
    }

    /// One read guard for the whole status.
    async fn status(&self) -> Result<MountReadings, DriverError> {
        let mount = self.0.mount.read().await;
        telescope::readings(&Members {
            device_id: self.device_id(),
            mount: &mount,
        })
        .await
    }

    async fn get_site(&self) -> Result<MountSiteInfo, DriverError> {
        let (latitude_deg, longitude_deg, elevation_m) =
            self.0.mount.read().await.get_site().await?;
        Ok(MountSiteInfo {
            latitude_deg,
            longitude_deg,
            elevation_m,
        })
    }

    async fn set_site(&mut self, site: MountSiteInfo) -> Result<(), DriverError> {
        self.0
            .mount
            .write()
            .await
            .set_site(site.latitude_deg, site.longitude_deg, site.elevation_m)
            .await
    }

    async fn get_clock(&self) -> Result<MountClock, DriverError> {
        let ole = self.0.mount.read().await.get_utc_date().await?;
        Ok(telescope::clock(ole_to_unix_seconds(ole)))
    }

    async fn set_clock(&mut self, clock: MountClock) -> Result<(), DriverError> {
        self.0
            .mount
            .write()
            .await
            .set_utc_date(unix_seconds_to_ole(clock.utc_unix_seconds))
            .await
    }

    async fn site_abilities(&self) -> Result<MountSiteAbilities, DriverError> {
        Ok(telescope::SITE_ABILITIES)
    }

    async fn can_find_home(&self) -> Result<bool, DriverError> {
        let caps = self.0.mount.read().await.get_capabilities().await?;
        Ok(caps.can_find_home)
    }

    async fn find_home(&mut self) -> Result<(), DriverError> {
        self.0.mount.read().await.find_home().await
    }

    async fn at_home(&self) -> Result<bool, DriverError> {
        self.0.mount.read().await.at_home().await
    }

    async fn can_set_park(&self) -> Result<bool, DriverError> {
        let caps = self.0.mount.read().await.get_capabilities().await?;
        Ok(caps.can_set_park)
    }

    async fn set_park(&mut self) -> Result<(), DriverError> {
        self.0.mount.read().await.set_park().await
    }

    async fn describe(&self) -> MountDescription {
        self.0.mount.read().await.describe().await
    }
}

/// The members of one status read, under the read guard the status holds.
/// Each is one command on the STA worker; `RightAscension` with
/// `Declination` and `Altitude` with `Azimuth` are one command each.
struct Members<'a> {
    device_id: &'a str,
    mount: &'a AscomMountWrapper,
}

#[async_trait]
impl telescope::TelescopeMembers for Members<'_> {
    async fn coordinates(&self) -> Result<(f64, f64), DriverError> {
        self.mount.get_coordinates().await
    }

    async fn tracking(&self) -> Result<bool, DriverError> {
        self.mount.get_tracking().await
    }

    async fn slewing(&self) -> Result<bool, DriverError> {
        self.mount.is_slewing().await
    }

    async fn at_park(&self) -> Result<bool, DriverError> {
        self.mount.is_parked().await
    }

    async fn altitude_azimuth(&self) -> (Result<f64, DriverError>, Result<f64, DriverError>) {
        match self.mount.get_alt_az().await {
            Ok((altitude, azimuth)) => (Ok(altitude), Ok(azimuth)),
            Err(e) => {
                let again = DriverError::failed(e.kind(), e.to_string());
                (Err(e), Err(again))
            }
        }
    }

    async fn side_of_pier(&self) -> Result<PierSide, DriverError> {
        self.mount.get_side_of_pier().await
    }

    async fn sidereal_time(&self) -> Result<f64, DriverError> {
        self.mount.get_sidereal_time().await
    }

    async fn at_home(&self) -> Result<bool, DriverError> {
        self.mount.at_home().await
    }

    /// From the capability batch: a refused probe leaves the capabilities
    /// unanswered.
    async fn status_capabilities(&self) -> (Result<(), DriverError>, StatusCapabilities) {
        match self.mount.get_capabilities().await {
            Ok(caps) => (
                match &caps.refusal {
                    None => Ok(()),
                    Some(refusal) => Err(DriverError::failed(FailureKind::Fault, refusal.clone())),
                },
                StatusCapabilities {
                    can_park: caps.can_park,
                    can_slew: caps.can_slew,
                    can_sync: caps.can_sync,
                    can_pulse_guide: caps.can_pulse_guide,
                },
            ),
            Err(err) => {
                tracing::warn!(
                    "Failed to query ASCOM mount capabilities for {}: {}. Marking capabilities unavailable.",
                    self.device_id,
                    err
                );
                (Err(err), StatusCapabilities::default())
            }
        }
    }

    /// The rate can be set when the mount offers one, as its description
    /// says (`MountDriver::tracking_rates`).
    async fn tracking_rate(&self) -> (Result<TrackingRate, DriverError>, bool) {
        let rate = self.mount.get_tracking_rate().await;
        let can_set = !MountDriver::tracking_rates(self.mount).await.is_empty();
        (rate, can_set)
    }
}
