//! A mount behind a [`MountDriver`]: a serial mount, an Alpaca telescope, an
//! INDI telescope, an ASCOM telescope over COM or the simulated mount.
//!
//! Which requests an operation makes of the mount is the driver's; this file
//! adds what is the same for every driver: the time a goto may take to be
//! accepted, the wait for a guide pulse to end, the sentences an operator
//! reads, and the status and capability shapes the application uses.

use super::Mount;
use crate::device::{
    mount_status_field, FieldAvailability, MountSite, MountSiteCapabilities, MountStatus,
    MountTimeInfo,
};
use crate::device_capabilities::driver::mount_capabilities;
use crate::device_capabilities::types::DeviceCapabilities;
use crate::device_manager::error::DeviceOpError;
use crate::device_manager::failure::DeviceFailure;
use crate::device_manager::identity::DeviceIdentity;
use crate::device_manager::rig::{RigDriver, Slot};
use crate::device_manager::DeviceManager;
use crate::error::SkotiqError;
use crate::timeout_ops::{with_timeout, Timeouts};
use async_trait::async_trait;
use skotiq_device::{DriverError, MountDriver};
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{Notify, RwLock};
use tokio::time::Instant;

type Driver = dyn MountDriver + Send + Sync;

/// What differs by protocol around a [`MountDriver`]: its name in messages
/// and the sentence for each operation the protocol's driver does not offer
/// (`None`: the driver's own words).
struct Protocol {
    /// "Native", "Alpaca", "INDI", "ASCOM": in "Native mount not connected"
    /// and logs.
    name: &'static str,
    /// The protocol inside a sentence: "native", "Alpaca", "INDI", "ASCOM".
    in_sentence: &'static str,
    no_alt_az_slew: Option<&'static str>,
    no_axis_move: Option<&'static str>,
    /// Whether a guide pulse is waited out before the call returns. The
    /// simulated mount applies a pulse the moment it is sent.
    waits_out_pulses: bool,
}

const VENDOR: Protocol = Protocol {
    name: "Native",
    in_sentence: "native",
    no_alt_az_slew: Some("Alt/Az slew is not supported for native serial mounts"),
    no_axis_move: Some("Native SDK does not support mount axis movement"),
    waits_out_pulses: true,
};

const ALPACA: Protocol = Protocol {
    name: "Alpaca",
    in_sentence: "Alpaca",
    no_alt_az_slew: None,
    no_axis_move: None,
    waits_out_pulses: true,
};

const INDI: Protocol = Protocol {
    name: "INDI",
    in_sentence: "INDI",
    no_alt_az_slew: None,
    no_axis_move: None,
    waits_out_pulses: true,
};

const SIMULATOR: Protocol = Protocol {
    name: "Simulator",
    in_sentence: "simulator",
    no_alt_az_slew: None,
    no_axis_move: None,
    waits_out_pulses: false,
};

#[cfg(windows)]
const ASCOM: Protocol = Protocol {
    name: "ASCOM",
    in_sentence: "ASCOM",
    no_alt_az_slew: None,
    no_axis_move: None,
    waits_out_pulses: true,
};

pub(crate) struct DriverMount {
    device_id: String,
    driver: Slot<Driver>,
    protocol: &'static Protocol,
    /// Ends the wait for a running guide pulse when the mount is stopped.
    pulse_stopped: Notify,
}

impl DriverMount {
    /// A serial mount: the driver keeps state between calls and holds the
    /// port, so it is reached one call at a time.
    pub(crate) fn vendor(device_id: &str, driver: Box<Driver>) -> Self {
        Self {
            device_id: device_id.to_string(),
            driver: Slot::held(driver),
            protocol: &VENDOR,
            pulse_stopped: Notify::new(),
        }
    }

    pub(crate) fn alpaca(device_id: &str, mount: skotiq_alpaca::AlpacaMount) -> Self {
        Self {
            device_id: device_id.to_string(),
            driver: Slot::per_call(move || Box::new(mount.clone()) as Box<Driver>),
            protocol: &ALPACA,
            pulse_stopped: Notify::new(),
        }
    }

    pub(crate) fn indi(
        device_id: &str,
        client: Arc<RwLock<skotiq_indi::IndiClient>>,
        device_name: &str,
    ) -> Self {
        let device_name = device_name.to_string();
        Self {
            device_id: device_id.to_string(),
            driver: Slot::per_call(move || {
                Box::new(skotiq_indi::IndiMount::new(client.clone(), &device_name)) as Box<Driver>
            }),
            protocol: &INDI,
            pulse_stopped: Notify::new(),
        }
    }

    /// The simulated mount: its state is the simulator's, so a driver value
    /// is made for every call.
    pub(crate) fn simulator(device_id: &str) -> Self {
        let id = device_id.to_string();
        Self {
            device_id: device_id.to_string(),
            driver: Slot::per_call(move || {
                Box::new(crate::simulator::driver::mount::SimMountDriver::new(&id)) as Box<Driver>
            }),
            protocol: &SIMULATOR,
            pulse_stopped: Notify::new(),
        }
    }

    /// An ASCOM telescope over COM: a clone of the driver shares the
    /// wrapper and the lock that orders its calls.
    #[cfg(windows)]
    pub(crate) fn ascom(
        device_id: &str,
        mount: crate::ascom_wrapper::mount::AscomMountWrapper,
    ) -> Self {
        let mount = super::com::ComMountDriver::new(device_id, mount);
        Self {
            device_id: device_id.to_string(),
            driver: Slot::per_call(move || Box::new(mount.clone()) as Box<Driver>),
            protocol: &ASCOM,
            pulse_stopped: Notify::new(),
        }
    }

    fn gone(&self) -> DeviceOpError {
        DeviceOpError::not_connected(
            Some(self.device_id.clone()),
            format!("{} mount not connected", self.protocol.name),
        )
    }

    /// `error` in the driver's words, or in `sentence` when the driver says
    /// the mount has no such operation.
    fn or_unsupported(error: DriverError, sentence: Option<&'static str>) -> DeviceOpError {
        match (error.kind(), sentence) {
            (skotiq_device::FailureKind::NotSupported, Some(sentence)) => {
                DeviceOpError::unsupported(sentence)
            }
            _ => DeviceOpError::from(error),
        }
    }

    fn failed(&self, what: String, error: DriverError) -> DeviceOpError {
        DeviceOpError::caused_by(
            Some(self.device_id.clone()),
            format!("{what}: {error}"),
            error,
        )
    }
}

#[async_trait]
impl RigDriver for DriverMount {
    async fn disconnect(&self) -> Result<(), DriverError> {
        match self.driver.take().await {
            Some(mut mount) => mount.disconnect().await,
            None => Ok(()),
        }
    }

    async fn heartbeat(&self) -> Result<bool, DeviceFailure> {
        let mount = self.driver.read().await.ok_or_else(|| {
            DeviceFailure::words(format!(
                "{} mount {} not registered in device manager",
                self.protocol.name, self.device_id
            ))
        })?;
        mount.heartbeat().await.map_err(|e| {
            DeviceFailure::of_driver(
                format!("{} mount liveness probe failed: {}", self.protocol.name, e),
                &e,
            )
        })
    }

    async fn identity(&self) -> Option<DeviceIdentity> {
        // A protocol device has no identity beyond its address.
        if !std::ptr::eq(self.protocol, &VENDOR) {
            return None;
        }
        let mount = self.driver.read().await?;
        Some(DeviceManager::identity_from_device(
            &self.device_id,
            &*mount,
        ))
    }
}

#[async_trait]
impl Mount for DriverMount {
    async fn slew(&self, ra: f64, dec: f64) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        with_timeout(
            async {
                mount
                    .slew_to_coordinates(ra, dec)
                    .await
                    .map_err(|e| SkotiqError::from(DeviceOpError::from(e)))
            },
            Timeouts::long_slew(),
            &self.device_id,
            "slew_to_coordinates",
        )
        .await
        .map_err(|e| {
            tracing::error!("mount_slew {} error: {}", self.protocol.name, e);
            DeviceOpError::from(e)
        })
    }

    async fn slew_alt_az(&self, altitude: f64, azimuth: f64) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        let slew = tokio::time::timeout(
            Timeouts::long_slew(),
            mount.slew_to_alt_az(altitude, azimuth),
        )
        .await;
        match slew {
            Ok(Ok(())) => Ok(()),
            Ok(Err(e)) => Err(Self::or_unsupported(e, self.protocol.no_alt_az_slew)),
            Err(_) => Err(DeviceOpError::from(SkotiqError::device_timeout(
                self.device_id.clone(),
                "slew_to_alt_az",
                Timeouts::long_slew().as_secs_f64(),
            ))),
        }
        .map_err(|e| {
            tracing::error!("mount_slew_alt_az {} error: {}", self.protocol.name, e);
            e
        })
    }

    async fn abort(&self) -> Result<(), DeviceOpError> {
        self.pulse_stopped.notify_waiters();
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount.abort_slew().await.map_err(DeviceOpError::from)
    }

    async fn move_axis(&self, axis: i32, rate: f64) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount.move_axis(axis, rate).await.map_err(|e| {
            tracing::error!("mount_move_axis {} error: {}", self.protocol.name, e);
            Self::or_unsupported(e, self.protocol.no_axis_move)
        })
    }

    async fn select_move_rate(&self, index: u32) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount.select_move_rate(index).await.map_err(|e| {
            tracing::error!("mount_select_move_rate {} error: {}", self.protocol.name, e);
            Self::or_unsupported(e, self.protocol.no_axis_move)
        })
    }

    async fn park(&self) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount.park().await.map_err(|e| {
            self.failed(
                format!(
                    "Failed to park {} mount {}",
                    self.protocol.in_sentence, self.device_id
                ),
                e,
            )
        })
    }

    async fn unpark(&self) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount.unpark().await.map_err(DeviceOpError::from)
    }

    async fn find_home(&self) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount.find_home().await.map_err(|e| {
            tracing::error!("mount_find_home {} error: {}", self.protocol.name, e);
            DeviceOpError::from(e)
        })
    }

    async fn can_find_home(&self) -> Result<bool, DeviceOpError> {
        let mount = self.driver.read().await.ok_or_else(|| self.gone())?;
        mount.can_find_home().await.map_err(DeviceOpError::from)
    }

    async fn set_park(&self) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount.set_park().await.map_err(|e| {
            tracing::error!("mount_set_park {} error: {}", self.protocol.name, e);
            DeviceOpError::from(e)
        })
    }

    async fn can_set_park(&self) -> Result<bool, DeviceOpError> {
        let mount = self.driver.read().await.ok_or_else(|| self.gone())?;
        mount.can_set_park().await.map_err(DeviceOpError::from)
    }

    async fn sync(&self, ra: f64, dec: f64) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount.sync_to_coordinates(ra, dec).await.map_err(|e| {
            self.failed(
                format!(
                    "Failed to sync {} mount {} to RA={:.4} Dec={:.4}",
                    self.protocol.in_sentence, self.device_id, ra, dec
                ),
                e,
            )
        })
    }

    async fn coordinates(&self) -> Result<(f64, f64), DeviceOpError> {
        let mount = self.driver.read().await.ok_or_else(|| self.gone())?;
        mount.get_coordinates().await.map_err(DeviceOpError::from)
    }

    async fn pulse_guide_support(&self) -> Result<skotiq_device::PulseGuideSupport, DeviceOpError> {
        let mount = self.driver.read().await.ok_or_else(|| self.gone())?;
        Ok(mount.pulse_guide_support().await)
    }

    async fn destination_side_of_pier(
        &self,
        ra: f64,
        dec: f64,
    ) -> Result<Option<skotiq_device::PierSide>, DeviceOpError> {
        let mount = self.driver.read().await.ok_or_else(|| self.gone())?;
        match mount.destination_side_of_pier(ra, dec).await {
            Ok(skotiq_device::PierSide::Unknown) => Ok(None),
            Ok(side) => Ok(Some(side)),
            Err(e) if e.kind() == skotiq_device::FailureKind::NotSupported => Ok(None),
            Err(e) => Err(DeviceOpError::from(e)),
        }
    }

    async fn status(&self) -> Result<MountStatus, DeviceOpError> {
        let mount = self.driver.read().await.ok_or_else(|| self.gone())?;
        let read = mount.status().await.map_err(DeviceOpError::from)?;

        let mut availability = DeviceManager::mount_status_availability_map();
        if read.parked.is_none() {
            // `parked: false` below is not an observation; consumers that
            // act on the park state refuse to trust it
            // (`parked_from_status`).
            availability.insert(
                mount_status_field::PARKED.to_string(),
                FieldAvailability::Unsupported,
            );
        }
        // A mount that answers `Unknown` does not report its pier side.
        let side_of_pier = DeviceManager::availability_from_native_result(
            read.side_of_pier.and_then(|side| match side {
                skotiq_device::PierSide::Unknown => Err(DriverError::NotSupported),
                side => Ok(side),
            }),
            mount_status_field::SIDE_OF_PIER,
            &mut availability,
        );
        let altitude = DeviceManager::availability_from_native_result(
            read.altitude,
            mount_status_field::ALTITUDE,
            &mut availability,
        );
        let azimuth = DeviceManager::availability_from_native_result(
            read.azimuth,
            mount_status_field::AZIMUTH,
            &mut availability,
        );
        let sidereal_time = DeviceManager::availability_from_native_result(
            read.sidereal_time,
            mount_status_field::SIDEREAL_TIME,
            &mut availability,
        );
        let at_home = DeviceManager::availability_from_native_result(
            read.at_home,
            mount_status_field::AT_HOME,
            &mut availability,
        );
        let tracking_rate = DeviceManager::availability_from_native_result(
            read.tracking_rate,
            mount_status_field::TRACKING_RATE,
            &mut availability,
        );
        DeviceManager::availability_from_native_result(
            read.capabilities,
            mount_status_field::CAPABILITIES,
            &mut availability,
        );

        Ok(MountStatus {
            connected: true,
            tracking: read.tracking,
            slewing: read.slewing,
            parked: read.parked.unwrap_or(false),
            at_home,
            side_of_pier,
            right_ascension: read.right_ascension,
            declination: read.declination,
            altitude,
            azimuth,
            sidereal_time,
            tracking_rate,
            can_park: read.can_park,
            can_slew: read.can_slew,
            can_sync: read.can_sync,
            can_pulse_guide: read.can_pulse_guide,
            can_set_tracking_rate: read.can_set_tracking_rate,
            availability,
        })
    }

    async fn set_tracking(&self, enabled: bool) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount.set_tracking(enabled).await.map_err(|e| {
            self.failed(
                format!(
                    "Failed to set {} mount {} tracking={}",
                    self.protocol.in_sentence, self.device_id, enabled
                ),
                e,
            )
        })
    }

    async fn pulse_guide(
        &self,
        dir: skotiq_device::GuideDirection,
        duration_ms: u32,
    ) -> Result<(), DeviceOpError> {
        let stopped = self.pulse_stopped.notified();
        let sent = {
            let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
            let sent = Instant::now();
            mount
                .pulse_guide(dir, duration_ms)
                .await
                .map_err(|e| super::pulse_error(&self.device_id, e))?;
            sent
        };
        if !self.protocol.waits_out_pulses {
            return Ok(());
        }
        let ends = pulse_nominal_end(sent, Instant::now(), duration_ms);
        let wait = wait_for_pulse_end(ends, duration_ms, || async {
            match self.driver.read().await {
                Some(mount) => mount.is_pulse_guiding().await,
                None => Err(DriverError::NotConnected),
            }
        });
        tokio::select! {
            ended = wait => ended.map_err(|e| super::pulse_error(&self.device_id, e)),
            () = stopped => Ok(()),
        }
    }

    async fn set_tracking_rate(&self, rate: i32) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        let tracking_rate = match rate {
            0 => skotiq_device::TrackingRate::Sidereal,
            1 => skotiq_device::TrackingRate::Lunar,
            2 => skotiq_device::TrackingRate::Solar,
            3 => skotiq_device::TrackingRate::King,
            4 => skotiq_device::TrackingRate::Custom,
            _ => {
                return Err(DeviceOpError::invalid_parameter(format!(
                    "Invalid tracking rate: {}",
                    rate
                )))
            }
        };
        mount
            .set_tracking_rate(tracking_rate)
            .await
            .map_err(DeviceOpError::from)
    }

    async fn site(&self) -> Result<MountSite, DeviceOpError> {
        let mount = self.driver.read().await.ok_or_else(|| self.gone())?;
        let site = mount.get_site().await.map_err(DeviceOpError::from)?;
        Ok(MountSite {
            latitude_deg: site.latitude_deg,
            longitude_deg: site.longitude_deg,
            elevation_m: site.elevation_m,
        })
    }

    async fn set_site(&self, site: MountSite) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount
            .set_site(skotiq_device::MountSiteInfo {
                latitude_deg: site.latitude_deg,
                longitude_deg: site.longitude_deg,
                elevation_m: site.elevation_m,
            })
            .await
            .map_err(DeviceOpError::from)
    }

    async fn time(&self) -> Result<MountTimeInfo, DeviceOpError> {
        let mount = self.driver.read().await.ok_or_else(|| self.gone())?;
        let clock = mount.get_clock().await.map_err(DeviceOpError::from)?;
        Ok(MountTimeInfo {
            utc_unix_seconds: clock.utc_unix_seconds,
            utc_offset_hours: clock.utc_offset_hours,
        })
    }

    async fn set_time(&self, time: MountTimeInfo) -> Result<(), DeviceOpError> {
        let mut mount = self.driver.write().await.ok_or_else(|| self.gone())?;
        mount
            .set_clock(skotiq_device::MountClock {
                utc_unix_seconds: time.utc_unix_seconds,
                utc_offset_hours: time.utc_offset_hours,
            })
            .await
            .map_err(DeviceOpError::from)
    }

    async fn site_capabilities(&self) -> Result<MountSiteCapabilities, DeviceOpError> {
        let mount = self.driver.read().await.ok_or_else(|| self.gone())?;
        let abilities = mount.site_abilities().await.map_err(DeviceOpError::from)?;
        Ok(MountSiteCapabilities {
            can_read_site: abilities.can_read_site,
            can_write_site: abilities.can_write_site,
            can_read_time: abilities.can_read_time,
            can_write_time: abilities.can_write_time,
        })
    }

    async fn capabilities(&self, device_id: &str) -> Result<DeviceCapabilities, SkotiqError> {
        let mount = self.driver.read().await.ok_or_else(|| {
            SkotiqError::hardware_error(
                device_id,
                format!("{} mount not connected", self.protocol.name),
            )
        })?;
        Ok(DeviceCapabilities::Mount(mount_capabilities(
            mount.describe().await,
        )))
    }

    /// Drops a held driver, and with it the serial port, without sending the
    /// mount anything: `disconnect` sends a stop, and recovering a link must
    /// not halt a mount that may be slewing or tracking perfectly well.
    async fn release(&self) {
        if let Slot::Held(_) = self.driver {
            drop(self.driver.take().await);
        }
    }
}

/// How long past its nominal end a guide pulse may still read as running
/// before the wait for it gives up.
const PULSE_END_GRACE: Duration = Duration::from_secs(2);
const PULSE_END_POLL: Duration = Duration::from_millis(50);

/// When a pulse sent at `sent` and taken by the driver at `taken` ends by
/// its length. A driver that took as long as the pulse waited it out itself;
/// one that returned sooner may have started it as late as `taken`.
fn pulse_nominal_end(sent: Instant, taken: Instant, duration_ms: u32) -> Instant {
    let duration = Duration::from_millis(u64::from(duration_ms));
    if taken.duration_since(sent) >= duration {
        taken
    } else {
        taken + duration
    }
}

/// Waits until a guide pulse whose length ends at `nominal_end` is over.
///
/// An ITelescopeV4 driver returns from `PulseGuide` at once and reports the
/// pulse through `IsPulseGuiding`; older drivers often return when the pulse
/// ends. Either way the caller gets control back once the mount has stopped
/// correcting, so the next pulse or guide frame does not overlap this one
/// (NINA's direct guider waits the same way). A mount that cannot report
/// whether it is guiding is taken to be done when the pulse's length has
/// passed.
///
/// A pulse still reported after the grace period is a
/// [`DriverError::Timeout`] whose text is the whole sentence.
async fn wait_for_pulse_end<F, Fut>(
    nominal_end: Instant,
    duration_ms: u32,
    mut is_pulse_guiding: F,
) -> Result<(), DriverError>
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = Result<bool, DriverError>>,
{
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
