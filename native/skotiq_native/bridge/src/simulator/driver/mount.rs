//! The simulated mount as a [`MountDriver`], for
//! [`crate::device_manager::rig::mount::driver::DriverMount`].
//!
//! The mount is the simulator's one mount state; a driver value holds none,
//! so one made for an id that never went through connect answers exactly as
//! the connected one does, and the simulated mount's own `connected` flag
//! says whether it is connected. Every operation goes through the mount's
//! gate here ([`read_mount_status`] or [`require_mount_connected`]), which
//! consults the fault registry and moves the mount along its slew.

use super::refuse;
use crate::device::MountStatus;
use crate::device_manager::error::DeviceOpError;
use crate::simulator::mount::get_sim_mount;
use async_trait::async_trait;
use skotiq_device::{
    DeviceDriver, DriverError, GuideDirection, MountClock, MountDescription, MountDriver,
    MountReadings, MountSiteAbilities, MountSiteInfo, PierSide, Reading, TrackingRate, Vendor,
};
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(Debug)]
pub(crate) struct SimMountDriver {
    device_id: String,
    /// Whether the mount was connected at its last status read; see
    /// [`DeviceDriver::is_connected`].
    connected: AtomicBool,
}

impl SimMountDriver {
    pub(crate) fn new(device_id: &str) -> Self {
        let connected = get_sim_mount()
            .try_read()
            .is_ok_and(|mount| mount.status.connected);
        Self {
            device_id: device_id.to_string(),
            connected: AtomicBool::new(connected),
        }
    }

    async fn read(&self) -> Result<MountStatus, DriverError> {
        let status = read_mount_status().await.map_err(refuse)?;
        self.connected.store(true, Ordering::Relaxed);
        Ok(status)
    }

    async fn goto(&self, ra: f64, dec: f64) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        refuse_while_mount_slewing("slew").await?;
        // Travels to the target over time and records the pier side the
        // mount lands on.
        crate::simulator::mount::begin_sim_slew(ra, dec, chrono::Utc::now()).await;
        // A new target starts without the previous one's guide drift.
        crate::simulator::guiding::reset_sim_guide_offset().await;
        Ok(())
    }

    async fn goto_alt_az(&self, altitude: f64, azimuth: f64) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        refuse_while_mount_slewing("alt/az slew").await?;
        // The mount's state is equatorial; the horizon frame is derived
        // from it on every read.
        let site = crate::state::get_state()
            .get_observer_location()
            .ok()
            .flatten();
        let Some(site) = site else {
            return Err(DeviceOpError::unsupported(
                "Alt/Az slew needs an observer location; set the site first",
            ));
        };
        let now = chrono::Utc::now();
        let (ra, dec) = skotiq_astro_math::alt_az_to_ra_dec(
            altitude,
            azimuth,
            site.latitude,
            site.longitude,
            now,
        );
        crate::simulator::mount::begin_sim_slew(ra, dec, now).await;
        crate::simulator::guiding::reset_sim_guide_offset().await;
        Ok(())
    }

    async fn park_now(&self) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        refuse_while_mount_slewing("park").await?;
        // The slew is dropped before the park position is written, so a
        // status read in between cannot carry the mount back over it.
        crate::simulator::mount::cancel_sim_slew().await;
        let (ra, dec) = crate::simulator::mount::sim_park_position();
        let mut m = get_sim_mount().write().await;
        m.status.right_ascension = ra;
        m.status.declination = dec;
        m.status.parked = true;
        m.status.tracking = false;
        m.status.slewing = false;
        // A parked mount reports AtPark, not AtHome, though the simulator
        // parks on the pose it homes to (ASCOM resets AtHome on any slew).
        m.status.at_home = Some(false);
        drop(m);
        crate::simulator::guiding::reset_sim_guide_offset().await;
        Ok(())
    }

    async fn unpark_now(&self) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        let lst = crate::simulator::mount::sim_local_sidereal_time(chrono::Utc::now());
        let mut m = get_sim_mount().write().await;
        m.status.parked = false;
        crate::simulator::mount::seed_unknown_pier_side(&mut m.status, lst);
        Ok(())
    }

    async fn sync_now(&self, ra: f64, dec: f64) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        refuse_while_mount_slewing("sync").await?;
        // A sync redefines the pointing without moving the mount; a slew
        // left running would overwrite it on the next read.
        crate::simulator::mount::cancel_sim_slew().await;
        crate::simulator::runaway::clear_physical_pointing();
        let mut m = get_sim_mount().write().await;
        m.status.right_ascension = ra;
        m.status.declination = dec;
        m.status.slewing = false;
        Ok(())
    }

    async fn abort_now(&self) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        // The slew is dropped first, or the next read would carry the mount
        // on to the target it was told to stop traveling to.
        crate::simulator::mount::cancel_sim_slew().await;
        get_sim_mount().write().await.status.slewing = false;
        Ok(())
    }

    async fn move_axis_now(&self, rate: f64) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        // Not refused mid-slew: a rate of zero is how an axis is stopped.
        let mut m = get_sim_mount().write().await;
        m.status.slewing = rate != 0.0;
        if rate != 0.0 {
            m.status.at_home = Some(false);
        }
        Ok(())
    }

    async fn track(&self, enabled: bool) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        let lst = crate::simulator::mount::sim_local_sidereal_time(chrono::Utc::now());
        let mut m = get_sim_mount().write().await;
        m.status.tracking = enabled;
        if enabled {
            crate::simulator::mount::seed_unknown_pier_side(&mut m.status, lst);
            // Tracking turns the RA axis off the home pose.
            m.status.at_home = Some(false);
        }
        Ok(())
    }

    async fn set_rate(&self, rate: TrackingRate) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        get_sim_mount().write().await.status.tracking_rate = Some(rate);
        Ok(())
    }

    async fn pulse(
        &self,
        direction: GuideDirection,
        duration_ms: u32,
    ) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        // The pulse moves the simulated star field, so the built-in guider
        // can calibrate and guide on the simulator.
        crate::simulator::guiding::advance_sim_guide_pulse(
            match direction {
                GuideDirection::North => "north",
                GuideDirection::South => "south",
                GuideDirection::East => "east",
                GuideDirection::West => "west",
            },
            duration_ms,
        )
        .await;
        Ok(())
    }

    async fn home_now(&self) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        refuse_while_mount_slewing("home").await?;
        // Travels to the home pose and reports AtHome once it has arrived
        // and settled.
        crate::simulator::mount::begin_sim_home().await;
        crate::simulator::guiding::reset_sim_guide_offset().await;
        Ok(())
    }

    async fn set_park_now(&self) -> Result<(), DeviceOpError> {
        require_mount_connected().await?;
        refuse_while_mount_slewing("set park").await?;
        let (ra, dec) = {
            let m = get_sim_mount().read().await;
            (m.status.right_ascension, m.status.declination)
        };
        crate::simulator::mount::set_sim_park_position(ra, dec);
        Ok(())
    }
}

/// The mount's status now, behind the `mount.status` fault key.
///
/// Altitude, azimuth and sidereal time are derived from the mount's RA/Dec,
/// the observer location and the clock, so they move with the sky; without a
/// site they are unsupported. Pier side is the mechanical state a slew left,
/// not derived.
async fn read_mount_status() -> Result<MountStatus, DeviceOpError> {
    if let Err(e) = crate::simulator::faults::check("mount.status").await {
        // `unplug`: the mount's cable or hub dropped.
        if crate::simulator::faults::take_unplug("mount.status").is_some() {
            get_sim_mount().write().await.status.connected = false;
        }
        return Err(e);
    }
    if !get_sim_mount().read().await.status.connected {
        return Err(crate::simulator::gate::not_connected("mount"));
    }
    crate::simulator::runaway::step().await?;
    advance_mount_motion().await;
    let mut status = get_sim_mount().read().await.status.clone();
    apply_derived_mount_telemetry(&mut status, observer_site(), chrono::Utc::now());
    Ok(status)
}

/// Bring an in-flight simulated slew up to the present.
///
/// `crate::simulator::advance_sim_slew` is interpolation, not a motor: nothing runs it
/// on a timer, so the mount is only ever as far along as the last caller that
/// asked. Both gates in this module run it, which is what makes "where is the
/// mount right now" the same answer whether the caller is reading status or
/// issuing a command.
///
/// A stalled mount keeps answering truthfully — it simply never gets closer to
/// the target. Suppressing the advance here (rather than failing the slew
/// command) is what makes the app's slew timeout the only thing that can detect
/// it, exactly as on real hardware.
async fn advance_mount_motion() {
    if crate::simulator::faults::is_stalled("mount.slew") {
        return;
    }
    crate::simulator::mount::advance_sim_slew().await;
}

/// Configured observer location as `(latitude, longitude)`, if the app has one.
fn observer_site() -> Option<(f64, f64)> {
    crate::state::get_state()
        .get_observer_location()
        .ok()
        .flatten()
        .map(|loc| (loc.latitude, loc.longitude))
}

/// Overwrite the horizon-frame fields of `status` with values computed from its
/// own RA/Dec at `now`, and set the matching availability entries.
///
/// `side_of_pier` is left exactly as stored — it is the one optional mount field
/// that is not a function of the current pointing.
fn apply_derived_mount_telemetry(
    status: &mut MountStatus,
    site: Option<(f64, f64)>,
    now: chrono::DateTime<chrono::Utc>,
) {
    use crate::device::{mount_status_field as field, FieldAvailability};
    use skotiq_astro_math::{calculate_alt_az, julian_day, local_sidereal_time};

    let Some((latitude, longitude)) = site else {
        let reason = FieldAvailability::Unsupported;
        status.altitude = None;
        status.azimuth = None;
        status.sidereal_time = None;
        for key in [field::ALTITUDE, field::AZIMUTH, field::SIDEREAL_TIME] {
            status.availability.insert(key.to_string(), reason.clone());
        }
        return;
    };

    let lst = local_sidereal_time(julian_day(&now), longitude);
    let (altitude, azimuth) = calculate_alt_az(
        status.right_ascension,
        status.declination,
        latitude,
        longitude,
        now,
    );

    status.altitude = Some(altitude);
    status.azimuth = Some(azimuth);
    status.sidereal_time = Some(lst);

    for key in [field::ALTITUDE, field::AZIMUTH, field::SIDEREAL_TIME] {
        status
            .availability
            .insert(key.to_string(), FieldAvailability::Available);
    }
}

/// The gate every mount command passes, behind the `mount.command` fault key.
///
/// It brings the mount's motion up to now, so a command acts on wherever the
/// axes have reached, as on a real mount, whether or not anyone polled the
/// status in between.
async fn require_mount_connected() -> Result<(), DeviceOpError> {
    crate::simulator::faults::check("mount.command").await?;
    if !get_sim_mount().read().await.status.connected {
        return Err(crate::simulator::gate::not_connected("mount"));
    }
    crate::simulator::runaway::step().await?;
    advance_mount_motion().await;
    Ok(())
}

/// Refuse a mount command that a real driver will not accept while the axes are
/// still moving.
///
/// ASCOM raises `InvalidOperationException` for a slew or sync issued
/// mid-slew and INDI rejects the coordinate set.
///
/// Must be called AFTER [`require_mount_connected`], which is what advances the
/// motion (under the fault gate) so "is it still moving" is answered as of now
/// rather than as of the last status poll.
async fn refuse_while_mount_slewing(operation: &str) -> Result<(), DeviceOpError> {
    // Both signals, because they can disagree: `sim_slew_in_flight` covers a
    // goto (including its settle tail) even when a fault has frozen the
    // interpolation, while `status.slewing` also covers a manual axis move,
    // which has no interpolation cell at all.
    let moving = crate::simulator::mount::sim_slew_in_flight().await
        || get_sim_mount().read().await.status.slewing;
    if moving {
        return Err(DeviceOpError::Message(format!(
            "Simulated mount is slewing and refused {}. Abort the slew or wait for it to finish.",
            operation
        )));
    }
    Ok(())
}

/// A field the status leaves out reads as one the mount does not report.
fn reading<T>(value: Option<T>) -> Reading<T> {
    value.ok_or(DriverError::NotSupported)
}

#[async_trait]
impl DeviceDriver for SimMountDriver {
    fn id(&self) -> &str {
        &self.device_id
    }

    fn name(&self) -> &str {
        "Simulated Mount"
    }

    fn vendor(&self) -> Vendor {
        Vendor::Other("Simulator".to_string())
    }

    fn is_connected(&self) -> bool {
        self.connected.load(Ordering::Relaxed)
    }

    async fn connect(&mut self) -> Result<(), DriverError> {
        #[cfg(test)]
        crate::simulator::assert_sim_singleton_held("the simulated mount's connection");
        get_sim_mount().write().await.status.connected = true;
        Ok(())
    }

    async fn disconnect(&mut self) -> Result<(), DriverError> {
        #[cfg(test)]
        crate::simulator::assert_sim_singleton_held("the simulated mount's connection");
        get_sim_mount().write().await.status.connected = false;
        tracing::info!("Simulator disconnected: id={} type=Mount", self.device_id);
        Ok(())
    }
}

#[async_trait]
impl MountDriver for SimMountDriver {
    async fn heartbeat(&self) -> Result<bool, DriverError> {
        Ok(get_sim_mount().read().await.status.connected)
    }

    async fn slew_to_coordinates(
        &mut self,
        ra_hours: f64,
        dec_degrees: f64,
    ) -> Result<(), DriverError> {
        self.goto(ra_hours, dec_degrees).await.map_err(refuse)
    }

    async fn slew_to_alt_az(
        &mut self,
        altitude_deg: f64,
        azimuth_deg: f64,
    ) -> Result<(), DriverError> {
        self.goto_alt_az(altitude_deg, azimuth_deg)
            .await
            .map_err(refuse)
    }

    async fn get_coordinates(&self) -> Result<(f64, f64), DriverError> {
        let status = self.read().await?;
        Ok((status.right_ascension, status.declination))
    }

    async fn sync_to_coordinates(
        &mut self,
        ra_hours: f64,
        dec_degrees: f64,
    ) -> Result<(), DriverError> {
        self.sync_now(ra_hours, dec_degrees).await.map_err(refuse)
    }

    async fn park(&mut self) -> Result<(), DriverError> {
        self.park_now().await.map_err(refuse)
    }

    async fn unpark(&mut self) -> Result<(), DriverError> {
        self.unpark_now().await.map_err(refuse)
    }

    async fn is_slewing(&self) -> Result<bool, DriverError> {
        Ok(self.read().await?.slewing)
    }

    async fn is_parked(&self) -> Result<bool, DriverError> {
        Ok(self.read().await?.parked)
    }

    async fn pulse_guide(
        &mut self,
        direction: GuideDirection,
        duration_ms: u32,
    ) -> Result<(), DriverError> {
        self.pulse(direction, duration_ms).await.map_err(refuse)
    }

    async fn abort_slew(&mut self) -> Result<(), DriverError> {
        self.abort_now().await.map_err(refuse)
    }

    async fn move_axis(&mut self, _axis: i32, rate: f64) -> Result<(), DriverError> {
        self.move_axis_now(rate).await.map_err(refuse)
    }

    async fn set_tracking(&mut self, enabled: bool) -> Result<(), DriverError> {
        self.track(enabled).await.map_err(refuse)
    }

    async fn get_tracking(&self) -> Result<bool, DriverError> {
        Ok(self.read().await?.tracking)
    }

    async fn set_tracking_rate(&mut self, rate: TrackingRate) -> Result<(), DriverError> {
        self.set_rate(rate).await.map_err(refuse)
    }

    async fn get_tracking_rate(&self) -> Result<TrackingRate, DriverError> {
        reading(self.read().await?.tracking_rate)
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
        skotiq_device::PulseGuideSupport {
            can_pulse_guide: Some(true),
            guide_rates_deg_per_sec: Some((
                skotiq_device::PulseGuideSupport::HALF_SIDEREAL_DEG_PER_SEC,
                skotiq_device::PulseGuideSupport::HALF_SIDEREAL_DEG_PER_SEC,
            )),
        }
    }

    async fn get_side_of_pier(&self) -> Result<PierSide, DriverError> {
        reading(self.read().await?.side_of_pier)
    }

    /// The side a slew started now would land on, by the rule the simulated
    /// slew itself follows; without a site the mount keeps its side.
    async fn destination_side_of_pier(&self, ra: f64, _dec: f64) -> Result<PierSide, DriverError> {
        match crate::simulator::mount::sim_local_sidereal_time(chrono::Utc::now()) {
            Some(lst) => Ok(crate::simulator::mount::pier_side_after_slew_to(ra, lst)),
            None => reading(self.read().await?.side_of_pier),
        }
    }

    async fn get_alt_az(&self) -> Result<(f64, f64), DriverError> {
        let status = self.read().await?;
        reading(status.altitude.zip(status.azimuth))
    }

    async fn get_sidereal_time(&self) -> Result<f64, DriverError> {
        reading(self.read().await?.sidereal_time)
    }

    async fn status(&self) -> Result<MountReadings, DriverError> {
        let status = self.read().await?;
        Ok(MountReadings {
            right_ascension: status.right_ascension,
            declination: status.declination,
            tracking: status.tracking,
            slewing: status.slewing,
            parked: Some(status.parked),
            at_home: reading(status.at_home),
            side_of_pier: reading(status.side_of_pier),
            altitude: reading(status.altitude),
            azimuth: reading(status.azimuth),
            sidereal_time: reading(status.sidereal_time),
            tracking_rate: reading(status.tracking_rate),
            capabilities: Ok(()),
            can_park: status.can_park,
            can_slew: status.can_slew,
            can_sync: status.can_sync,
            can_pulse_guide: status.can_pulse_guide,
            can_set_tracking_rate: status.can_set_tracking_rate,
        })
    }

    async fn describe(&self) -> MountDescription {
        crate::simulator::capabilities::mount_description()
    }

    async fn get_site(&self) -> Result<MountSiteInfo, DriverError> {
        let location = crate::state::get_state()
            .get_observer_location()
            .map_err(|e| refuse(DeviceOpError::from(e.to_string())))?;
        match location {
            Some(loc) => Ok(MountSiteInfo {
                latitude_deg: loc.latitude,
                longitude_deg: loc.longitude,
                elevation_m: Some(loc.elevation),
            }),
            None => Err(refuse(DeviceOpError::unsupported(
                "The simulated mount has no site until the observer location is set",
            ))),
        }
    }

    async fn set_site(&mut self, _site: MountSiteInfo) -> Result<(), DriverError> {
        Ok(())
    }

    async fn get_clock(&self) -> Result<MountClock, DriverError> {
        Ok(MountClock {
            utc_unix_seconds: chrono::Utc::now().timestamp(),
            utc_offset_hours: 0.0,
        })
    }

    async fn set_clock(&mut self, _clock: MountClock) -> Result<(), DriverError> {
        Ok(())
    }

    async fn site_abilities(&self) -> Result<MountSiteAbilities, DriverError> {
        Ok(MountSiteAbilities {
            can_read_site: true,
            can_write_site: true,
            can_read_time: true,
            can_write_time: true,
        })
    }

    async fn can_find_home(&self) -> Result<bool, DriverError> {
        self.read().await?;
        Ok(true)
    }

    async fn find_home(&mut self) -> Result<(), DriverError> {
        self.home_now().await.map_err(refuse)
    }

    async fn at_home(&self) -> Result<bool, DriverError> {
        reading(self.read().await?.at_home)
    }

    async fn can_set_park(&self) -> Result<bool, DriverError> {
        self.read().await?;
        Ok(true)
    }

    async fn set_park(&mut self) -> Result<(), DriverError> {
        self.set_park_now().await.map_err(refuse)
    }
}

#[cfg(test)]
#[path = "mount_motion_tests.rs"]
mod motion_tests;

#[cfg(test)]
#[path = "mount_telemetry_tests.rs"]
mod telemetry_tests;
