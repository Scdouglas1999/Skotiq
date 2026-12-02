//! The filter wheel behind its handle, once per protocol. Slots are 0-based.
//! The ASCOM filter wheel, over Alpaca or COM, is
//! [`super::ascom::AscomFilterWheel`].

use super::{closed, RigDriver, Slot};
use crate::device_capabilities::types::FilterWheelCapabilities;
use crate::device_manager::error::DeviceOpError;
use crate::device_manager::failure::DeviceFailure;
use crate::device_manager::identity::DeviceIdentity;
use crate::device_manager::DeviceManager;
use crate::error::SkotiqError;
use async_trait::async_trait;
use skotiq_device::{DriverError, FilterWheelDriver};
use std::time::Duration;

#[async_trait]
pub(crate) trait FilterWheel: RigDriver {
    /// Turns the wheel to `slot` and returns once it is there, as far as the
    /// protocol can tell.
    async fn move_to_slot(&self, slot: i32) -> Result<(), DeviceOpError>;

    async fn position(&self) -> Result<i32, DeviceOpError>;

    async fn is_moving(&self) -> Result<bool, DeviceOpError>;

    /// Whether the wheel is turning, for a caller that has just read
    /// `position`. ASCOM reports motion as position -1, so that one read
    /// answers both and the wheel is not asked twice.
    async fn is_moving_at(&self, _position: i32) -> Result<bool, DeviceOpError> {
        self.is_moving().await
    }

    /// The number of slots and their names.
    async fn config(&self) -> Result<(i32, Vec<String>), DeviceOpError>;

    /// Stores `names` in the wheel, slot 0 first.
    async fn set_names(&self, names: Vec<String>) -> Result<(), DeviceOpError>;

    /// The slots and their focus offsets, and whether they can be renamed.
    async fn capabilities(&self, device_id: &str) -> Result<FilterWheelCapabilities, SkotiqError>;
}

type Driver = dyn FilterWheelDriver + Send + Sync;

/// A filter wheel behind a [`FilterWheelDriver`]: a vendor SDK wheel, an
/// INDI wheel or the simulated one.
pub(crate) struct DriverFilterWheel {
    device_id: String,
    driver: Slot<Driver>,
    /// "Native", "INDI" or "Simulator", in messages.
    protocol: &'static str,
    /// The protocol inside a sentence: "native", "INDI", "simulated".
    in_sentence: &'static str,
    /// Whether a move returns once the wheel reads back the slot, and a
    /// failed move or name read is told as this wheel's failure. The
    /// simulated wheel answers at once, in its own words.
    confirms_moves: bool,
    /// What is said when the driver cannot store filter names.
    no_names: Option<&'static str>,
    /// The names this host keeps for a vendor wheel that stores none,
    /// slot 0 first; `None` for an INDI wheel, whose driver answers for
    /// its names.
    labels: Option<std::sync::Mutex<Vec<String>>>,
}

impl DriverFilterWheel {
    /// A vendor SDK wheel: the driver keeps state between calls, so it is
    /// reached one call at a time.
    pub(crate) fn vendor(device_id: &str, driver: Box<Driver>) -> Self {
        Self {
            device_id: device_id.to_string(),
            driver: Slot::held(driver),
            protocol: "Native",
            in_sentence: "native",
            confirms_moves: true,
            no_names: None,
            labels: Some(Default::default()),
        }
    }

    pub(crate) fn indi(
        device_id: &str,
        client: std::sync::Arc<tokio::sync::RwLock<skotiq_indi::IndiClient>>,
        device_name: &str,
    ) -> Self {
        let device_name = device_name.to_string();
        Self {
            device_id: device_id.to_string(),
            driver: Slot::per_call(move || {
                Box::new(skotiq_indi::IndiFilterWheel::new(
                    client.clone(),
                    &device_name,
                )) as Box<Driver>
            }),
            protocol: "INDI",
            in_sentence: "INDI",
            confirms_moves: true,
            no_names: Some("INDI filter name setting is unavailable in this manager path"),
            labels: None,
        }
    }

    /// The simulated wheel: its state is the simulator's, so a driver value
    /// is made for every call, and it stores the names it is given.
    pub(crate) fn simulator(device_id: &str) -> Self {
        let id = device_id.to_string();
        Self {
            device_id: device_id.to_string(),
            driver: Slot::per_call(move || {
                Box::new(crate::simulator::driver::filter_wheel::SimFilterWheelDriver::new(&id))
                    as Box<Driver>
            }),
            protocol: "Simulator",
            in_sentence: "simulated",
            confirms_moves: false,
            no_names: None,
            labels: None,
        }
    }

    /// `names` as the wheel reports them, with each slot the host labels
    /// under its label.
    fn labeled(&self, mut names: Vec<String>) -> Vec<String> {
        let Some(labels) = &self.labels else {
            return names;
        };
        let labels = labels.lock().unwrap_or_else(|e| e.into_inner());
        for (name, label) in names.iter_mut().zip(labels.iter()) {
            name.clone_from(label);
        }
        names
    }

    fn not_connected(&self) -> DeviceOpError {
        DeviceOpError::not_connected(
            Some(self.device_id.clone()),
            format!("{} filter wheel not connected", self.protocol),
        )
    }
}

#[async_trait]
impl RigDriver for DriverFilterWheel {
    async fn disconnect(&self) -> Result<(), DriverError> {
        match self.driver.take().await {
            Some(mut wheel) => wheel.disconnect().await,
            None => Ok(()),
        }
    }

    async fn heartbeat(&self) -> Result<bool, DeviceFailure> {
        let Some(wheel) = self.driver.read().await else {
            return Ok(false);
        };
        wheel.heartbeat().await.map_err(|e| {
            DeviceFailure::of_driver(
                format!(
                    "{} filter wheel liveness probe failed: {}",
                    self.protocol, e
                ),
                &e,
            )
        })
    }

    async fn identity(&self) -> Option<DeviceIdentity> {
        let Slot::Held(_) = self.driver else {
            return None;
        };
        let driver = self.driver.read().await?;
        Some(DeviceManager::identity_from_device(
            &self.device_id,
            &*driver,
        ))
    }
}

#[async_trait]
impl FilterWheel for DriverFilterWheel {
    async fn move_to_slot(&self, slot: i32) -> Result<(), DeviceOpError> {
        let device_id = &self.device_id;
        let mut wheel = self
            .driver
            .write()
            .await
            .ok_or_else(|| self.not_connected())?;
        if !self.confirms_moves {
            return wheel
                .move_to_position(slot)
                .await
                .map_err(DeviceOpError::from);
        }
        wheel.move_to_position(slot).await.map_err(|e| {
            DeviceOpError::caused_by(
                Some(device_id.clone()),
                format!(
                    "Failed to move {} filter wheel {} to slot {}: {}",
                    self.in_sentence, device_id, slot, e
                ),
                e,
            )
        })?;
        // The read-back below reaches the driver again; a held driver is
        // released first.
        drop(wheel);

        // Several vendor SDKs acknowledge the command before the motor
        // starts, and a ZWO EFW can return SDK success for a command that
        // never changes the encoder position. The move has succeeded only
        // once the wheel reads back the requested slot.
        super::ascom::wait_for_slot(
            self.protocol,
            device_id,
            slot,
            Duration::from_secs(60),
            || async {
                let wheel = self
                    .driver
                    .read()
                    .await
                    .ok_or_else(|| self.not_connected())?;
                wheel.get_position().await.map_err(|error| {
                    if closed(&error) {
                        self.not_connected()
                    } else {
                        DeviceOpError::from(error)
                    }
                })
            },
        )
        .await
    }

    async fn position(&self) -> Result<i32, DeviceOpError> {
        let wheel = self
            .driver
            .read()
            .await
            .ok_or_else(|| self.not_connected())?;
        wheel.get_position().await.map_err(DeviceOpError::from)
    }

    async fn is_moving(&self) -> Result<bool, DeviceOpError> {
        let wheel = self
            .driver
            .read()
            .await
            .ok_or_else(|| self.not_connected())?;
        wheel.is_moving().await.map_err(DeviceOpError::from)
    }

    /// A failed read is reported as one. An empty list instead would make the
    /// callers answer "filter not found in the wheel" for what is a
    /// connection problem.
    async fn config(&self) -> Result<(i32, Vec<String>), DeviceOpError> {
        let wheel = self
            .driver
            .read()
            .await
            .ok_or_else(|| self.not_connected())?;
        let names = wheel.get_filter_names().await.map_err(|e| {
            if !self.confirms_moves {
                return DeviceOpError::from(e);
            }
            DeviceOpError::caused_by(
                Some(self.device_id.clone()),
                format!(
                    "Failed to read {} filter names for {}: {}",
                    self.in_sentence, self.device_id, e
                ),
                e,
            )
        })?;
        Ok((wheel.get_filter_count().await, self.labeled(names)))
    }

    async fn set_names(&self, names: Vec<String>) -> Result<(), DeviceOpError> {
        let mut wheel = self
            .driver
            .write()
            .await
            .ok_or_else(|| self.not_connected())?;
        if let Some(labels) = &self.labels {
            if !wheel.can_set_filter_names().await {
                *labels.lock().unwrap_or_else(|e| e.into_inner()) = names;
                return Ok(());
            }
        }
        wheel
            .set_filter_names(names)
            .await
            .map_err(|e| match (e.kind(), self.no_names) {
                (skotiq_device::FailureKind::NotSupported, Some(sentence)) => {
                    tracing::warn!("filter_wheel_set_filter_names: {}", sentence);
                    DeviceOpError::unsupported(sentence)
                }
                _ => DeviceOpError::from(e),
            })
    }

    async fn capabilities(&self, device_id: &str) -> Result<FilterWheelCapabilities, SkotiqError> {
        let wheel = self.driver.read().await.ok_or_else(|| {
            SkotiqError::hardware_error(
                device_id,
                format!("{} filter wheel not connected", self.protocol),
            )
        })?;
        let position_count = wheel.get_filter_count().await;
        let can_set_filter_names = self.labels.is_some() || wheel.can_set_filter_names().await;
        let (focus_offsets, can_set_focus_offsets) = match wheel.focus_offsets().await {
            Some(offsets) => (offsets, true),
            None => (Vec::new(), false),
        };
        Ok(FilterWheelCapabilities {
            position_count,
            focus_offsets,
            can_set_filter_names,
            can_set_focus_offsets,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use skotiq_device::{DeviceDriver, Vendor};
    use std::sync::Arc;

    /// A vendor wheel that accepts a move and stays at slot 1.
    #[derive(Debug)]
    struct StuckWheel {
        connected: bool,
        motion_read_fails: bool,
    }

    #[async_trait]
    impl DeviceDriver for StuckWheel {
        fn id(&self) -> &str {
            "native:test:0"
        }

        fn name(&self) -> &str {
            "Stuck wheel"
        }

        fn vendor(&self) -> Vendor {
            Vendor::Zwo
        }

        fn is_connected(&self) -> bool {
            self.connected
        }

        async fn connect(&mut self) -> Result<(), DriverError> {
            self.connected = true;
            Ok(())
        }

        async fn disconnect(&mut self) -> Result<(), DriverError> {
            self.connected = false;
            Ok(())
        }
    }

    #[async_trait]
    impl FilterWheelDriver for StuckWheel {
        async fn move_to_position(&mut self, _position: i32) -> Result<(), DriverError> {
            Ok(())
        }

        async fn get_position(&self) -> Result<i32, DriverError> {
            if self.connected {
                Ok(1)
            } else {
                Err(DriverError::NotConnected)
            }
        }

        async fn is_moving(&self) -> Result<bool, DriverError> {
            if self.motion_read_fails {
                Err(DriverError::SdkError("motion read failed".to_string()))
            } else {
                Ok(false)
            }
        }

        async fn get_filter_count(&self) -> i32 {
            7
        }

        async fn get_filter_names(&self) -> Result<Vec<String>, DriverError> {
            Ok(Vec::new())
        }

        async fn set_filter_name(
            &mut self,
            _position: i32,
            _name: String,
        ) -> Result<(), DriverError> {
            Ok(())
        }
    }

    #[tokio::test]
    async fn a_vendor_wheel_is_read_and_closed_while_a_move_waits_for_arrival() {
        let wheel = Arc::new(DriverFilterWheel::vendor(
            "native:test:0",
            Box::new(StuckWheel {
                connected: true,
                motion_read_fails: false,
            }),
        ));
        let moving = tokio::spawn({
            let wheel = wheel.clone();
            async move { wheel.move_to_slot(3).await }
        });
        tokio::time::sleep(Duration::from_millis(250)).await;
        assert!(
            !moving.is_finished(),
            "the move waits for the wheel to arrive"
        );

        let read = tokio::time::timeout(Duration::from_millis(500), wheel.position()).await;
        assert!(
            matches!(read, Ok(Ok(1))),
            "a read does not wait for the move: {read:?}"
        );
        assert_eq!(wheel.heartbeat().await, Ok(true));

        tokio::time::timeout(Duration::from_millis(500), wheel.disconnect())
            .await
            .expect("a disconnect does not wait for the move")
            .expect("disconnect");
        let ended = tokio::time::timeout(Duration::from_secs(2), moving)
            .await
            .expect("the move ends once the wheel is closed")
            .expect("move task");
        assert!(
            matches!(ended, Err(DeviceOpError::NotConnected { .. })),
            "{ended:?}"
        );
    }

    /// A wheel that stores no names, as the Atik EFW and FLI wheels.
    #[derive(Debug)]
    struct NamelessWheel;

    #[async_trait]
    impl DeviceDriver for NamelessWheel {
        fn id(&self) -> &str {
            "native:test:1"
        }
        fn name(&self) -> &str {
            "Nameless wheel"
        }
        fn vendor(&self) -> Vendor {
            Vendor::Atik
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

    #[async_trait]
    impl FilterWheelDriver for NamelessWheel {
        async fn can_set_filter_names(&self) -> bool {
            false
        }
        async fn move_to_position(&mut self, _position: i32) -> Result<(), DriverError> {
            Ok(())
        }
        async fn get_position(&self) -> Result<i32, DriverError> {
            Ok(0)
        }
        async fn is_moving(&self) -> Result<bool, DriverError> {
            Ok(false)
        }
        async fn get_filter_count(&self) -> i32 {
            3
        }
        async fn get_filter_names(&self) -> Result<Vec<String>, DriverError> {
            Ok((0..3).map(skotiq_device::default_filter_name).collect())
        }
        async fn set_filter_name(
            &mut self,
            _position: i32,
            _name: String,
        ) -> Result<(), DriverError> {
            Err(DriverError::NotSupported)
        }
    }

    #[tokio::test]
    async fn a_wheel_that_stores_no_names_shows_the_names_the_host_was_given() {
        let wheel = DriverFilterWheel::vendor("native:test:1", Box::new(NamelessWheel));
        wheel
            .set_names(vec!["L".to_string(), "Ha".to_string()])
            .await
            .expect("the host keeps the names");
        let (count, names) = wheel.config().await.unwrap();
        assert_eq!(count, 3);
        assert_eq!(names, ["L", "Ha", "Filter 3"]);
        let capabilities = wheel.capabilities("native:test:1").await.unwrap();
        assert_eq!(capabilities.position_count, 3);
        assert!(capabilities.can_set_filter_names);
    }

    #[tokio::test]
    async fn an_unreadable_wheel_is_not_reported_as_stopped() {
        let wheel = DriverFilterWheel::vendor(
            "native:test:0",
            Box::new(StuckWheel {
                connected: true,
                motion_read_fails: true,
            }),
        );
        let error = wheel.is_moving().await.unwrap_err();
        assert!(error.to_string().contains("motion read failed"), "{error}");
    }
}
