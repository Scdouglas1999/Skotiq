//! An ASCOM telescope (`ITelescopeV4`) over COM, on the STA worker.
//!
//! A `Can*` probe the driver does not implement raises
//! `PropertyNotImplemented`; it reads as the feature absent, so the app
//! never offers a command the driver will refuse. An unreadable
//! `AlignmentMode` is not taken for equatorial.

use crate::ascom_wrapper::com::{Com, MountCom};
use crate::ascom_wrapper::sta_device::{QueueWait, StaDevice};
use crate::device_manager::error::DeviceOpError;
use crate::timeout_ops::Timeouts;
use skotiq_device::{
    DeviceDriver, DriverError, GuideDirection, MountDescription, MountDriver, MoveRate,
    TrackingRate, Vendor,
};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

/// ASCOM mount capabilities returned from the device
#[derive(Debug, Clone, Default)]
pub struct AscomMountCapabilities {
    pub can_slew: bool,
    pub can_slew_async: bool,
    pub can_sync: bool,
    pub can_park: bool,
    pub can_unpark: bool,
    pub can_set_park: bool,
    pub can_pulse_guide: bool,
    pub can_set_tracking: bool,
    pub can_find_home: bool,
    pub can_move_axis_primary: bool,
    pub can_move_axis_secondary: bool,
    /// From `AxisRates` of each axis that can move; a driver that fails the
    /// read reports none.
    pub move_rates: Vec<MoveRate>,
    pub is_equatorial: bool,
    /// The first `Can*` probe the driver refused, in its words. A probe it
    /// does not implement is an answer (the feature is absent); a refused
    /// one leaves its `false` above unknown.
    pub refusal: Option<String>,
}

/// An ASCOM mount whose COM object lives on the shared STA worker.
pub struct AscomMountWrapper {
    id: String,
    name: String,
    device: StaDevice<MountCom>,
    connected: AtomicBool,
}

impl std::fmt::Debug for AscomMountWrapper {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AscomMountWrapper")
            .field("id", &self.id)
            .finish()
    }
}

fn not_created(what: &str, error: skotiq_ascom::AscomError) -> String {
    format!("Failed to create ASCOM {what}: {error}")
}

/// The driver is told `Connected = false` when the wrapper goes away; the
/// COM object is then released on the worker.
fn close(mount: &mut MountCom) {
    if let Err(e) = mount.disconnect() {
        tracing::warn!("ASCOM mount STA-worker shutdown disconnect failed: {}", e);
    }
}

/// A `Can*` gate before a command: `false` is `NotSupported`, an unreadable
/// probe is a failure in `what`'s words.
fn gated(
    probe: skotiq_ascom::AscomResult<bool>,
    what: &str,
    command: impl FnOnce() -> skotiq_ascom::AscomResult<()>,
) -> Result<(), DriverError> {
    match probe {
        Ok(true) => command().map_err(super::ascom_error),
        Ok(false) => Err(DriverError::NotSupported),
        Err(e) => Err(DriverError::SdkError(format!(
            "Failed to check {what}: {e}"
        ))),
    }
}

impl AscomMountWrapper {
    pub fn new(prog_id: String) -> Result<Self, String> {
        let create_id = prog_id.clone();
        let (device, ()) = StaDevice::open(
            "Mount",
            move || {
                Com::open(&create_id)
                    .map(MountCom::over)
                    .map_err(|e| not_created("mount", e))
            },
            |_| (),
            close,
        )?;
        Ok(Self::over(prog_id, device, false))
    }

    /// The worker makes one COM call at a time, on a thread it shares with
    /// every other ASCOM device. A driver call that never returns fills the
    /// queue; a call then gives up after the write timeout instead of holding
    /// every device lock its caller holds.
    fn over(prog_id: String, device: StaDevice<MountCom>, connected: bool) -> Self {
        let device = device
            .waiting_at_most(QueueWait {
                wait: Timeouts::property_write(),
                full: format!(
                    "Operation timeout: ASCOM mount {prog_id} is not taking commands: an earlier \
                 driver call has not returned"
                ),
            })
            .stopped_as(|| {
                DeviceOpError::Message(
                    "Unknown error: ASCOM mount worker thread is not running".to_string(),
                )
            });
        Self {
            id: prog_id.clone(),
            name: prog_id,
            device,
            connected: AtomicBool::new(connected),
        }
    }

    async fn call<T: Send + 'static>(
        &self,
        operation: &str,
        timeout: Duration,
        call: impl FnOnce(&mut MountCom) -> skotiq_ascom::AscomResult<T> + Send + 'static,
    ) -> Result<T, DriverError> {
        self.device
            .run(operation, timeout, call)
            .await
            .map_err(DriverError::from)
    }

    async fn read<T: Send + 'static>(
        &self,
        operation: &str,
        call: impl FnOnce(&mut MountCom) -> skotiq_ascom::AscomResult<T> + Send + 'static,
    ) -> Result<T, DriverError> {
        self.call(operation, Timeouts::property_read(), call).await
    }

    /// A command that starts the mount moving (or changes where it thinks it
    /// is): dropped unrun if its caller stopped waiting before the worker
    /// reached it.
    async fn motion(
        &self,
        operation: &str,
        timeout: Duration,
        call: impl FnOnce(&mut MountCom) -> Result<(), DriverError> + Send + 'static,
    ) -> Result<(), DriverError> {
        self.device.run_motion(operation, timeout, call).await
    }

    /// The capability probes in one worker call. `CanPark` is read once more
    /// on its own and that answer is the one kept.
    pub async fn get_capabilities(&self) -> Result<AscomMountCapabilities, DriverError> {
        let mut caps = self
            .device
            .run_as("get_capabilities", Timeouts::property_read(), |m| {
                let mut refusal = None;
                let mut probe = |read: skotiq_ascom::AscomResult<bool>| match read {
                    Ok(answer) => answer,
                    Err(e) => {
                        let e = super::ascom_error(e);
                        if e.kind() != skotiq_device::FailureKind::NotSupported {
                            refusal.get_or_insert_with(|| e.to_string());
                        }
                        false
                    }
                };
                let mut caps = AscomMountCapabilities {
                    can_slew: probe(m.can_slew()),
                    can_slew_async: probe(m.can_slew_async()),
                    can_sync: probe(m.can_sync()),
                    can_set_tracking: probe(m.can_set_tracking()),
                    can_park: probe(m.can_park()),
                    can_unpark: probe(m.can_unpark()),
                    can_pulse_guide: probe(m.can_pulse_guide()),
                    can_move_axis_primary: probe(m.can_move_axis(0)),
                    can_move_axis_secondary: probe(m.can_move_axis(1)),
                    can_set_park: probe(m.can_set_park()),
                    can_find_home: probe(m.can_find_home()),
                    ..AscomMountCapabilities::default()
                };
                let rates_of = |axis: i32, can_move: bool| {
                    can_move.then(|| m.axis_rates_for_axis(axis).ok()).flatten()
                };
                caps.move_rates = skotiq_device::ascom::telescope::move_rates_of_axes(
                    rates_of(0, caps.can_move_axis_primary),
                    rates_of(1, caps.can_move_axis_secondary),
                );
                caps.is_equatorial = m.alignment_mode().is_ok_and(|mode| {
                    skotiq_device::ascom::AlignmentMode::from(mode).is_equatorial()
                });
                caps.refusal = refusal;
                Ok::<_, DriverError>(caps)
            })
            .await?;
        match self.can_park().await {
            Ok(can_park) => caps.can_park = can_park,
            Err(err) => tracing::warn!("Failed to query mount CanPark: {}", err),
        }
        Ok(caps)
    }

    pub async fn can_park(&self) -> Result<bool, DriverError> {
        self.read("can_park", |m| m.can_park()).await
    }

    pub async fn slew_to_alt_az(&self, alt: f64, az: f64) -> Result<(), DriverError> {
        self.motion("slew_to_alt_az", Timeouts::long_slew(), move |m| {
            m.slew_to_alt_az_async(alt, az).map_err(super::ascom_error)
        })
        .await
    }

    /// Latitude, longitude and elevation. Elevation is optional in ASCOM:
    /// absent is `None`, not sea level.
    pub async fn get_site(&self) -> Result<(f64, f64, Option<f64>), DriverError> {
        self.read("get_site", |m| {
            m.site_latitude().and_then(|lat| {
                m.site_longitude()
                    .map(|lon| (lat, lon, m.site_elevation().ok()))
            })
        })
        .await
    }

    /// A driver that refuses the elevation keeps the latitude and longitude
    /// it took.
    pub async fn set_site(
        &self,
        latitude_deg: f64,
        longitude_deg: f64,
        elevation_m: Option<f64>,
    ) -> Result<(), DriverError> {
        self.call("set_site", Timeouts::property_write(), move |m| {
            m.set_site_latitude(latitude_deg).and_then(|_| {
                m.set_site_longitude(longitude_deg).map(|_| {
                    if let Some(value) = elevation_m {
                        if let Err(e) = m.set_site_elevation(value) {
                            tracing::warn!("ASCOM mount took lat/lon but refused elevation: {}", e);
                        }
                    }
                })
            })
        })
        .await
    }

    /// UTCDate as an OLE Automation date (days since 1899-12-30).
    pub async fn get_utc_date(&self) -> Result<f64, DriverError> {
        self.read("get_utc_date", |m| m.utc_date()).await
    }

    /// `IsPulseGuiding`: whether a guide pulse is still running.
    pub async fn is_pulse_guiding(&self) -> Result<bool, DriverError> {
        self.read("is_pulse_guiding", |m| m.is_pulse_guiding())
            .await
    }

    /// `EquatorialSystem`: the frame the driver takes and reports RA/Dec in.
    pub async fn equatorial_system(&self) -> Result<i32, DriverError> {
        self.read("equatorial_system", |m| m.equatorial_system())
            .await
    }

    pub async fn set_utc_date(&self, utc_date: f64) -> Result<(), DriverError> {
        self.call("set_utc_date", Timeouts::property_write(), move |m| {
            m.set_utc_date(utc_date)
        })
        .await
    }

    /// ITelescopeV3 drivers implement `FindHome` synchronously and return
    /// when the mount arrives, so the wait is the find-home timeout. A driver
    /// whose `CanFindHome` is false answers [`DriverError::NotSupported`].
    pub async fn find_home(&self) -> Result<(), DriverError> {
        self.motion("find_home", Timeouts::find_home(), |m| {
            gated(m.can_find_home(), "CanFindHome", || m.find_home())
        })
        .await
    }

    /// Stores the current position as the park position. A driver whose
    /// `CanSetPark` is false answers [`DriverError::NotSupported`].
    pub async fn set_park(&self) -> Result<(), DriverError> {
        self.motion("set_park", Timeouts::property_write(), |m| {
            gated(m.can_set_park(), "CanSetPark", || m.set_park())
        })
        .await
    }

    /// `AtHome`: whether the mount is stopped at its home position. ASCOM sets
    /// it only after a `FindHome` and clears it on the next slew.
    pub async fn at_home(&self) -> Result<bool, DriverError> {
        self.read("at_home", |m| m.at_home()).await
    }

    /// Moves an axis (0 = RA/azimuth, 1 = Dec/altitude) at `rate` degrees per
    /// second, positive north/east; rate 0 stops it, and a stop always runs.
    pub async fn move_axis(&mut self, axis: i32, rate: f64) -> Result<(), DriverError> {
        let move_axis = move |m: &mut MountCom| m.move_axis(axis, rate).map_err(super::ascom_error);
        if rate == 0.0 {
            self.device
                .run_as("move_axis", Timeouts::short_slew(), move_axis)
                .await
        } else {
            self.motion("move_axis", Timeouts::short_slew(), move_axis)
                .await
        }
    }
}

#[async_trait::async_trait]
impl DeviceDriver for AscomMountWrapper {
    fn id(&self) -> &str {
        &self.id
    }

    fn name(&self) -> &str {
        &self.name
    }

    fn vendor(&self) -> Vendor {
        Vendor::Ascom
    }

    fn is_connected(&self) -> bool {
        self.connected.load(Ordering::SeqCst)
    }

    async fn connect(&mut self) -> Result<(), DriverError> {
        self.call("connect", Timeouts::connection(), |m| m.connect())
            .await?;
        self.connected.store(true, Ordering::SeqCst);
        Ok(())
    }

    /// Releases the driver without commanding the mount, as the Alpaca path
    /// does: a slew still running belongs to whoever started it (the user in
    /// the driver's own app or the hand controller, often), and the driver
    /// keeps the hardware for its other clients.
    async fn disconnect(&mut self) -> Result<(), DriverError> {
        self.call("disconnect", Timeouts::connection(), |m| m.disconnect())
            .await?;
        self.connected.store(false, Ordering::SeqCst);
        Ok(())
    }
}

#[async_trait::async_trait]
impl MountDriver for AscomMountWrapper {
    async fn slew_to_coordinates(&mut self, ra: f64, dec: f64) -> Result<(), DriverError> {
        self.motion("slew_to_coordinates", Timeouts::long_slew(), move |m| {
            m.slew_to_coordinates_async(ra, dec)
                .map_err(super::ascom_error)
        })
        .await
    }

    async fn sync_to_coordinates(&mut self, ra: f64, dec: f64) -> Result<(), DriverError> {
        self.motion(
            "sync_to_coordinates",
            Timeouts::property_write(),
            move |m| gated(m.can_sync(), "CanSync", || m.sync_to_coordinates(ra, dec)),
        )
        .await
    }

    async fn park(&mut self) -> Result<(), DriverError> {
        self.motion("park", Timeouts::park(), |m| {
            gated(m.can_park(), "CanPark", || m.park())
        })
        .await
    }

    async fn unpark(&mut self) -> Result<(), DriverError> {
        self.motion("unpark", Timeouts::park(), |m| {
            m.unpark().map_err(super::ascom_error)
        })
        .await
    }

    async fn get_coordinates(&self) -> Result<(f64, f64), DriverError> {
        self.device
            .run_as("get_coordinates", Timeouts::property_read(), |m| {
                match (m.right_ascension(), m.declination()) {
                    (Ok(ra), Ok(dec)) => Ok((ra, dec)),
                    (Err(e), _) => Err(DriverError::SdkError(format!("Failed to get RA: {}", e))),
                    (_, Err(e)) => Err(DriverError::SdkError(format!("Failed to get DEC: {}", e))),
                }
            })
            .await
    }

    async fn is_slewing(&self) -> Result<bool, DriverError> {
        self.read("is_slewing", |m| m.slewing()).await
    }

    async fn is_parked(&self) -> Result<bool, DriverError> {
        self.read("is_parked", |m| m.at_park()).await
    }

    /// The wait is the pulse plus the short-slew timeout.
    async fn pulse_guide(
        &mut self,
        direction: GuideDirection,
        duration_ms: u32,
    ) -> Result<(), DriverError> {
        let ascom_direction = skotiq_device::ascom::telescope::guide_direction(direction);
        let timeout = Duration::from_millis(u64::from(duration_ms)) + Timeouts::short_slew();
        self.motion("pulse_guide", timeout, move |m| {
            m.pulse_guide(ascom_direction, duration_ms)
                .map_err(super::ascom_error)
        })
        .await
    }

    async fn abort_slew(&mut self) -> Result<(), DriverError> {
        self.call("abort_slew", Timeouts::property_write(), |m| m.abort_slew())
            .await
    }

    async fn set_tracking(&mut self, enabled: bool) -> Result<(), DriverError> {
        self.call("set_tracking", Timeouts::property_write(), move |m| {
            m.set_tracking(enabled)
        })
        .await
    }

    async fn get_tracking(&self) -> Result<bool, DriverError> {
        self.read("get_tracking", |m| m.tracking()).await
    }

    async fn get_side_of_pier(&self) -> Result<skotiq_device::PierSide, DriverError> {
        self.device
            .run_as("get_side_of_pier", Timeouts::property_read(), |m| {
                m.side_of_pier()
                    .map(skotiq_device::PierSide::from)
                    .map_err(|e| DriverError::SdkError(e.to_string()))
            })
            .await
    }

    /// A driver without `DestinationSideOfPier` answers not implemented,
    /// which reads as `NotSupported`.
    async fn destination_side_of_pier(
        &self,
        ra: f64,
        dec: f64,
    ) -> Result<skotiq_device::PierSide, DriverError> {
        self.read("destination_side_of_pier", move |m| {
            m.destination_side_of_pier(ra, dec)
                .map(skotiq_device::PierSide::from)
        })
        .await
    }

    async fn get_alt_az(&self) -> Result<(f64, f64), DriverError> {
        self.device
            .run_as("get_alt_az", Timeouts::property_read(), |m| {
                match (m.altitude(), m.azimuth()) {
                    (Ok(alt), Ok(az)) => Ok((alt, az)),
                    (Err(e), _) => Err(DriverError::SdkError(format!("Failed to get Alt: {}", e))),
                    (_, Err(e)) => Err(DriverError::SdkError(format!("Failed to get Az: {}", e))),
                }
            })
            .await
    }

    async fn get_sidereal_time(&self) -> Result<f64, DriverError> {
        self.read("get_sidereal_time", |m| m.sidereal_time()).await
    }

    async fn set_tracking_rate(&mut self, rate: TrackingRate) -> Result<(), DriverError> {
        let rate =
            skotiq_device::ascom::telescope::drive_rate(rate).ok_or(DriverError::NotSupported)?;
        self.call("set_tracking_rate", Timeouts::property_write(), move |m| {
            m.set_tracking_rate(rate)
        })
        .await
    }

    async fn get_tracking_rate(&self) -> Result<TrackingRate, DriverError> {
        self.read("get_tracking_rate", |m| m.tracking_rate())
            .await
            .map(TrackingRate::from)
    }

    /// The rates `TrackingRates` lists. A driver that cannot list them but
    /// reads `TrackingRate` offers the rate it tracks at, so a mount whose
    /// rate a restore puts back is not described as having none.
    async fn tracking_rates(&self) -> Vec<TrackingRate> {
        match self
            .read("get_tracking_rates", |m| m.tracking_rates())
            .await
        {
            Ok(codes) if !codes.0.is_empty() => {
                codes.0.into_iter().map(TrackingRate::from).collect()
            }
            _ => self
                .get_tracking_rate()
                .await
                .map(|rate| vec![rate])
                .unwrap_or_default(),
        }
    }

    /// The capability batch. A batch the worker cannot run describes a mount
    /// that offers nothing but the mandatory `AbortSlew`.
    async fn describe(&self) -> MountDescription {
        let caps = self.get_capabilities().await.unwrap_or_else(|e| {
            tracing::warn!(
                "Failed to read the ASCOM mount capabilities of {}: {}",
                self.id,
                e
            );
            AscomMountCapabilities::default()
        });
        MountDescription {
            can_slew: caps.can_slew,
            can_slew_async: caps.can_slew_async,
            can_sync: caps.can_sync,
            can_park: caps.can_park,
            can_unpark: caps.can_unpark,
            can_set_park: caps.can_set_park,
            can_find_home: caps.can_find_home,
            can_pulse_guide: caps.can_pulse_guide,
            can_set_tracking: caps.can_set_tracking,
            is_equatorial: caps.is_equatorial,
            can_abort_slew: true,
            can_move_axis: caps.can_move_axis_primary || caps.can_move_axis_secondary,
            axis_count: if caps.can_move_axis_secondary { 2 } else { 1 },
            move_rates: caps.move_rates,
            // The status reads the same members: both say the same thing.
            can_get_side_of_pier: self.get_side_of_pier().await.is_ok(),
            tracking_rates: self.tracking_rates().await,
            ..MountDescription::default()
        }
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

    /// Read in one worker call; a property the driver does not implement is
    /// `None`.
    async fn pulse_guide_support(&self) -> skotiq_device::PulseGuideSupport {
        self.device
            .run_as("pulse_guide_support", Timeouts::property_read(), |m| {
                let rates = match (m.guide_rate_right_ascension(), m.guide_rate_declination()) {
                    (Ok(ra), Ok(dec)) => Some((ra, dec)),
                    _ => None,
                };
                Ok::<_, DriverError>(skotiq_device::PulseGuideSupport {
                    can_pulse_guide: m.can_pulse_guide().ok(),
                    guide_rates_deg_per_sec: rates,
                })
            })
            .await
            .unwrap_or_default()
    }
}

#[cfg(test)]
pub(crate) mod test_support {
    use super::*;
    use crate::ascom_wrapper::fake_com::{not_implemented, telescope, Answer, Call, Scripted};
    use skotiq_ascom::com::{ComValue, Dispatch};

    #[derive(Debug, Clone)]
    pub struct TestMountResponses {
        pub coordinates: (f64, f64),
        pub alt_az: (f64, f64),
        pub tracking: bool,
        pub slewing: bool,
        pub parked: bool,
        pub side_of_pier: skotiq_device::PierSide,
        pub sidereal_time: f64,
        pub can_park: bool,
    }

    impl Default for TestMountResponses {
        fn default() -> Self {
            Self {
                coordinates: (0.0, 0.0),
                alt_az: (0.0, 0.0),
                tracking: false,
                slewing: false,
                parked: false,
                side_of_pier: skotiq_device::PierSide::Unknown,
                sidereal_time: 0.0,
                can_park: false,
            }
        }
    }

    /// A connected wrapper over a driver that answers `script` and hands
    /// each COM call to `saw` as one line.
    pub(crate) fn scripted_mount_wrapper(
        script: impl FnMut(&Call<'_>) -> Answer + Send + 'static,
        saw: impl Fn(String) + Send + 'static,
    ) -> AscomMountWrapper {
        let device = StaDevice::on_test_thread(
            "Mount",
            move || MountCom::over(Scripted::com(script, saw)),
            close,
        );
        AscomMountWrapper::over("test-mount".to_string(), device, true)
    }

    /// A mount that answers the reads in `responses` and implements nothing
    /// else.
    pub fn build_test_mount_wrapper(responses: TestMountResponses) -> AscomMountWrapper {
        let script = move |call: &Call<'_>| -> Answer {
            if call.dispatch != Dispatch::Get {
                return Err(not_implemented(call.member));
            }
            Ok(match call.member {
                "RightAscension" => ComValue::R8(responses.coordinates.0),
                "Declination" => ComValue::R8(responses.coordinates.1),
                "Altitude" => ComValue::R8(responses.alt_az.0),
                "Azimuth" => ComValue::R8(responses.alt_az.1),
                "Tracking" => ComValue::Bool(responses.tracking),
                "Slewing" => ComValue::Bool(responses.slewing),
                "AtPark" => ComValue::Bool(responses.parked),
                "SideOfPier" => ComValue::I4(match responses.side_of_pier {
                    skotiq_device::PierSide::East => 0,
                    skotiq_device::PierSide::West => 1,
                    skotiq_device::PierSide::Unknown => -1,
                }),
                "SiderealTime" => ComValue::R8(responses.sidereal_time),
                "CanPark" => ComValue::Bool(responses.can_park),
                other => return Err(not_implemented(other)),
            })
        };
        scripted_mount_wrapper(script, |_| {})
    }

    /// A connected wrapper over the scripted telescope of
    /// `fake_com::telescope`. Each COM call the worker makes is handed to
    /// `saw` as one line.
    pub fn build_recording_mount_wrapper(
        refuse: &'static [&'static str],
        saw: impl Fn(String) + Send + 'static,
    ) -> AscomMountWrapper {
        scripted_mount_wrapper(telescope(refuse), saw)
    }
}

#[cfg(test)]
mod tests {
    use super::test_support::scripted_mount_wrapper;
    use super::*;
    use crate::ascom_wrapper::fake_com::{telescope, Answer, Call};
    use skotiq_ascom::com::{ComValue, Dispatch};
    use std::sync::{Arc, Mutex};

    /// A driver that is not installed fails where it is opened, with what
    /// COM said, as every other ASCOM device does.
    #[test]
    fn a_driver_that_cannot_be_created_is_refused_with_the_com_error() {
        let error = AscomMountWrapper::new("Skotiq.NotInstalled.Telescope".to_string())
            .expect_err("a wrapper over no COM object");
        assert!(
            error.contains("Skotiq.NotInstalled.Telescope"),
            "the refusal does not name the driver: {error}"
        );
    }

    type Seen = Arc<Mutex<Vec<String>>>;

    fn recording(
        script: impl FnMut(&Call<'_>) -> Answer + Send + 'static,
    ) -> (AscomMountWrapper, Seen) {
        let seen: Seen = Default::default();
        let log = Arc::clone(&seen);
        let wrapper = scripted_mount_wrapper(script, move |line| {
            log.lock().expect("lock seen").push(line)
        });
        (wrapper, seen)
    }

    /// A driver whose first call does not return until `release` is
    /// dropped.
    fn wedged(release: std::sync::mpsc::Receiver<()>) -> impl FnMut(&Call<'_>) -> Answer {
        let mut inner = telescope(&[]);
        let mut first = true;
        move |call| {
            if std::mem::take(&mut first) {
                release
                    .recv()
                    .expect_err("the test releases the driver by hanging up");
            }
            inner(call)
        }
    }

    /// A driver call that never returns must not hang every later caller:
    /// with the worker stuck in its first call, the queue fills and every
    /// caller fails with a timeout.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_wedged_worker_fails_every_caller_instead_of_hanging() {
        let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();
        let (wrapper, _) = recording(wedged(release_rx));
        let wrapper = Arc::new(wrapper);
        let mut calls = tokio::task::JoinSet::new();
        for _ in 0..40 {
            let wrapper = Arc::clone(&wrapper);
            calls.spawn(async move { wrapper.get_tracking().await });
        }
        let results = tokio::time::timeout(Duration::from_secs(30), async {
            let mut results = Vec::new();
            while let Some(result) = calls.join_next().await {
                results.push(result.expect("call task panicked"));
            }
            results
        })
        .await
        .expect("a caller hung behind the wedged worker");
        assert_eq!(results.len(), 40);
        for result in results {
            let error = result.expect_err("a wedged worker answered");
            assert!(
                matches!(
                    crate::device_manager::error::DeviceOpError::from(error),
                    crate::device_manager::error::DeviceOpError::Timeout { .. }
                ),
                "a caller behind the wedged worker failed with something other than a timeout"
            );
        }
        drop(release_tx);
    }

    /// Behind a driver call that hung, a park or a move whose caller gave up
    /// is not run when the worker gets to it; a stop and a read still are.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_motion_command_nobody_waits_for_is_dropped() {
        let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();
        let (mut wrapper, seen) = recording(wedged(release_rx));
        let gave_up = Duration::from_millis(50);
        assert!(tokio::time::timeout(gave_up, wrapper.get_tracking())
            .await
            .is_err());
        assert!(
            tokio::time::timeout(gave_up, MountDriver::park(&mut wrapper))
                .await
                .is_err()
        );
        assert!(tokio::time::timeout(gave_up, wrapper.move_axis(0, 1.0))
            .await
            .is_err());
        assert!(tokio::time::timeout(gave_up, wrapper.move_axis(0, 0.0))
            .await
            .is_err());
        drop(release_tx);
        wrapper.abort_slew().await.expect("abort after release");
        let seen = seen.lock().expect("lock seen").clone();
        assert!(!seen.iter().any(|line| line == "call Park"), "{seen:?}");
        assert!(
            !seen
                .iter()
                .any(|line| line.starts_with("call MoveAxis 0 1")),
            "{seen:?}"
        );
        assert!(
            seen.iter()
                .any(|line| line.starts_with("call MoveAxis 0 0")),
            "{seen:?}"
        );
        assert_eq!(seen.last().map(String::as_str), Some("call AbortSlew"));
    }

    /// `CanPark` is read again on its own after the batch, and that answer
    /// is the one the capabilities carry.
    #[tokio::test]
    async fn the_capabilities_keep_the_second_can_park_answer() {
        let mut reads = 0;
        let mut inner = telescope(&[]);
        let (wrapper, _) = recording(move |call| {
            if call.dispatch == Dispatch::Get && call.member == "CanPark" {
                reads += 1;
                return Ok(ComValue::Bool(reads > 1));
            }
            inner(call)
        });
        let caps = wrapper.get_capabilities().await.expect("get_capabilities");
        assert!(caps.can_park);
    }

    /// Field test 2026-12-16, NYX-101: the status read the pier side (west)
    /// while the capabilities said `canGetSideOfPier: false`. A mount whose
    /// `SideOfPier` reads can tell its side; one that refuses it cannot.
    #[tokio::test]
    async fn the_description_says_whether_the_pier_side_reads() {
        let (reads, _) = recording(telescope(&[]));
        assert!(MountDriver::describe(&reads).await.can_get_side_of_pier);

        let (refuses, _) = recording(telescope(&["SideOfPier"]));
        assert!(!MountDriver::describe(&refuses).await.can_get_side_of_pier);
    }

    /// The description lists the `TrackingRates` the driver lists; one
    /// that cannot list them but reads `TrackingRate` offers that rate.
    #[tokio::test]
    async fn the_description_lists_the_tracking_rates() {
        let (lists, _) = recording(telescope(&[]));
        assert_eq!(
            MountDriver::describe(&lists).await.tracking_rates,
            vec![TrackingRate::Sidereal, TrackingRate::Lunar]
        );

        let (cannot_list, _) = recording(telescope(&["TrackingRates"]));
        assert_eq!(
            MountDriver::describe(&cannot_list).await.tracking_rates,
            vec![TrackingRate::Sidereal]
        );

        let (neither, _) = recording(telescope(&["TrackingRates", "TrackingRate"]));
        assert!(MountDriver::describe(&neither)
            .await
            .tracking_rates
            .is_empty());
    }

    /// The move rates are the `AxisRates` both axes report.
    #[tokio::test]
    async fn the_description_lists_the_rates_both_axes_report() {
        let mut inner = telescope(&[]);
        let (wrapper, seen) = recording(move |call| {
            if call.dispatch == Dispatch::Method && call.member == "AxisRates" {
                let maximum = if call.i4_arg(0) == 0 { 4.0 } else { 3.5 };
                return Ok(ComValue::Rates(vec![(0.0, maximum)]));
            }
            inner(call)
        });
        let description = MountDriver::describe(&wrapper).await;
        assert!(description.can_move_axis);
        assert_eq!(
            description.move_rates,
            vec![MoveRate {
                label: None,
                min_deg_s: Some(0.0),
                max_deg_s: Some(3.5),
                index: None,
            }]
        );
        let seen = seen.lock().expect("lock seen");
        assert!(seen.iter().any(|line| line == "call AxisRates 0"));
        assert!(seen.iter().any(|line| line == "call AxisRates 1"));
    }

    /// A driver that refuses `AxisRates` reports no rates; the rest of the
    /// capabilities stand and the refusal is not a capability refusal.
    #[tokio::test]
    async fn a_refused_axis_rates_read_is_no_rates() {
        let (wrapper, _) = recording(telescope(&["AxisRates"]));
        let caps = wrapper.get_capabilities().await.expect("get_capabilities");
        assert!(caps.can_move_axis_primary && caps.can_move_axis_secondary);
        assert!(caps.move_rates.is_empty());
        assert_eq!(caps.refusal, None);
    }

    /// An axis that cannot move is not asked for its rates.
    #[tokio::test]
    async fn an_axis_that_cannot_move_is_not_asked_for_rates() {
        let mut inner = telescope(&[]);
        let (wrapper, seen) = recording(move |call| {
            if call.member == "CanMoveAxis" && call.i4_arg(0) == 1 {
                return Ok(ComValue::Bool(false));
            }
            inner(call)
        });
        let caps = wrapper.get_capabilities().await.expect("get_capabilities");
        assert_eq!(caps.move_rates.len(), 1);
        let seen = seen.lock().expect("lock seen");
        assert!(!seen.iter().any(|line| line == "call AxisRates 1"));
    }

    #[tokio::test]
    async fn find_home_is_sent_to_a_driver_that_has_a_home() {
        let (wrapper, seen) = recording(telescope(&[]));
        wrapper.find_home().await.expect("find_home");
        assert_eq!(
            seen.lock().expect("lock seen").as_slice(),
            ["get CanFindHome", "call FindHome"]
        );
    }

    /// A driver whose CanFindHome is false is reported as unsupported, not as
    /// a driver fault, so the operator is told the mount has no home rather
    /// than that something broke.
    #[tokio::test]
    async fn find_home_on_a_driver_without_home_is_not_supported() {
        let mut inner = telescope(&[]);
        let (wrapper, _) = recording(move |call| {
            if call.member == "CanFindHome" {
                return Ok(ComValue::Bool(false));
            }
            inner(call)
        });
        assert!(matches!(
            wrapper.find_home().await,
            Err(DriverError::NotSupported)
        ));
    }

    #[tokio::test]
    async fn set_park_on_a_driver_without_set_park_is_not_supported() {
        let mut inner = telescope(&[]);
        let (wrapper, _) = recording(move |call| {
            if call.member == "CanSetPark" {
                return Ok(ComValue::Bool(false));
            }
            inner(call)
        });
        assert!(matches!(
            wrapper.set_park().await,
            Err(DriverError::NotSupported)
        ));
    }

    /// Disconnecting is not a motion command: a slew someone else started
    /// keeps going, as it does when an Alpaca mount is released.
    #[tokio::test]
    async fn disconnect_sends_no_motion_command() {
        let (mut wrapper, seen) = recording(telescope(&[]));
        wrapper.disconnect().await.expect("disconnect");
        assert_eq!(
            seen.lock().expect("lock seen").as_slice(),
            ["connection.disconnect"]
        );
        assert!(!wrapper.is_connected());
    }
}
