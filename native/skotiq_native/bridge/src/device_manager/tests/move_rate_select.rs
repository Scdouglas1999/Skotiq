//! A hand move at one of a mount's fixed rates: the rate is selected before
//! the axis starts, and a stop selects nothing.

use super::*;
use crate::device::DriverType;
use skotiq_device::{
    DeviceDriver, DriverError, GuideDirection, MountDriver, PierSide, TrackingRate, Vendor,
};
use std::sync::Mutex as StdMutex;

/// A mount that writes down every rate selection and axis move.
#[derive(Debug)]
struct RateMount {
    seen: Arc<StdMutex<Vec<String>>>,
}

impl RateMount {
    fn saw(&self, line: String) {
        self.seen.lock().expect("lock seen").push(line);
    }
}

#[async_trait::async_trait]
impl DeviceDriver for RateMount {
    fn id(&self) -> &str {
        "native:rates:test"
    }
    fn name(&self) -> &str {
        "Rate mount"
    }
    fn vendor(&self) -> Vendor {
        Vendor::Meade
    }
    fn is_connected(&self) -> bool {
        true
    }
    async fn connect(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn disconnect(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
}

#[async_trait::async_trait]
impl MountDriver for RateMount {
    async fn select_move_rate(&mut self, index: u32) -> Result<(), DriverError> {
        self.saw(format!("select {index}"));
        Ok(())
    }
    async fn move_axis(&mut self, axis: i32, rate: f64) -> Result<(), DriverError> {
        self.saw(format!("move {axis} {rate}"));
        Ok(())
    }
    async fn slew_to_coordinates(&mut self, _ra: f64, _dec: f64) -> Result<(), DriverError> {
        Ok(())
    }
    async fn get_coordinates(&self) -> Result<(f64, f64), DriverError> {
        Ok((5.5, 20.0))
    }
    async fn sync_to_coordinates(&mut self, _ra: f64, _dec: f64) -> Result<(), DriverError> {
        Ok(())
    }
    async fn park(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn unpark(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn is_slewing(&self) -> Result<bool, DriverError> {
        Ok(false)
    }
    async fn is_parked(&self) -> Result<bool, DriverError> {
        Ok(false)
    }
    async fn pulse_guide(
        &mut self,
        _direction: GuideDirection,
        _duration_ms: u32,
    ) -> Result<(), DriverError> {
        Ok(())
    }
    async fn abort_slew(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn set_tracking(&mut self, _enabled: bool) -> Result<(), DriverError> {
        Ok(())
    }
    async fn get_tracking(&self) -> Result<bool, DriverError> {
        Ok(true)
    }
    async fn set_tracking_rate(&mut self, _rate: TrackingRate) -> Result<(), DriverError> {
        Ok(())
    }
    async fn get_tracking_rate(&self) -> Result<TrackingRate, DriverError> {
        Ok(TrackingRate::Sidereal)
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
    async fn tracking_rates(&self) -> Vec<TrackingRate> {
        vec![TrackingRate::Sidereal]
    }
    async fn get_side_of_pier(&self) -> Result<PierSide, DriverError> {
        Ok(PierSide::Unknown)
    }
    async fn get_alt_az(&self) -> Result<(f64, f64), DriverError> {
        Ok((45.0, 180.0))
    }
    async fn get_sidereal_time(&self) -> Result<f64, DriverError> {
        Ok(3.0)
    }
}

#[tokio::test]
async fn a_move_at_a_fixed_rate_selects_it_first_and_a_stop_selects_nothing() {
    let id = "native:rates:test";
    let seen: Arc<StdMutex<Vec<String>>> = Default::default();
    let manager = build_device_manager();
    super::mount_home::register_mount(&manager, id, DriverType::Native).await;
    manager.hold_vendor_mount(
        id,
        Box::new(RateMount {
            seen: Arc::clone(&seen),
        }),
    );
    manager
        .mount_move_axis_at(id, 0, 1.0, Some(2))
        .await
        .expect("move at rate 2");
    manager
        .mount_move_axis_at(id, 0, 0.0, Some(2))
        .await
        .expect("stop");
    manager
        .mount_move_axis(id, 1, -0.5)
        .await
        .expect("move in degrees per second");
    assert_eq!(
        seen.lock().expect("lock seen").as_slice(),
        ["select 2", "move 0 1", "move 0 0", "move 1 -0.5"]
    );
}
