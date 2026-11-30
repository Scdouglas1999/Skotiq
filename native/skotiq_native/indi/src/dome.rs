//! INDI Dome wrapper
//!
//! Provides high-level dome control via INDI protocol.
//!
//! # `unwrap_or(false)` policy
//!
//! `IndiClient::get_switch` returns `Result<Option<bool>, IndiError>`. An
//! `Err`/`None` here means the INDI driver has not yet streamed the
//! property/element pair — e.g. `DOME_AUTOSYNC` is optional and many
//! observatory domes do not support it. The caller (`get_shutter_status`,
//! `at_home`, `is_parked`, `is_slaved`) treats absent property as the
//! "false/Unknown" sentinel, which is the semantically-correct mapping for
//! these read-side observers. Hardware *commands* are issued through
//! `set_switch` / `set_number`, which return `IndiResult` and propagate
//! errors normally — silent fallback here applies only to status probes.

use crate::client::IndiClient;
use crate::error::{IndiError, IndiResult};
use crate::protocol::names::*;
use crate::IndiPropertyState;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::RwLock;

/// Shutter status for INDI domes
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IndiShutterStatus {
    Open,
    Closed,
    Opening,
    Closing,
    Error,
    Unknown,
}

pub struct IndiDome {
    client: Arc<RwLock<IndiClient>>,
    device_name: String,
    last_shutter_command: Arc<RwLock<Option<IndiShutterStatus>>>,
}

impl IndiDome {
    pub fn new(client: Arc<RwLock<IndiClient>>, device_name: &str) -> Self {
        Self {
            client,
            device_name: device_name.to_string(),
            last_shutter_command: Arc::new(RwLock::new(None)),
        }
    }

    /// Get the current dome azimuth position in degrees (0-360)
    pub async fn get_azimuth(&self) -> IndiResult<f64> {
        let client = self.client.read().await;
        client
            .require_number(
                &self.device_name,
                ABS_DOME_POSITION,
                DOME_ABSOLUTE_POSITION,
                "Azimuth not available",
            )
            .await
    }

    pub async fn slew_to_azimuth(&self, azimuth: f64) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_number(
                &self.device_name,
                ABS_DOME_POSITION,
                DOME_ABSOLUTE_POSITION,
                azimuth,
            )
            .await
    }

    pub async fn slew_to_azimuth_with_timeout(
        &self,
        azimuth: f64,
        timeout: Option<Duration>,
    ) -> IndiResult<()> {
        // Read config outside the closure - async-friendly
        let timeout_duration = if let Some(t) = timeout {
            t
        } else {
            let client = self.client.read().await;
            Duration::from_secs(client.timeout_config().dome_slew_timeout_secs)
        };

        {
            let mut client = self.client.write().await;
            client
                .set_number(
                    &self.device_name,
                    ABS_DOME_POSITION,
                    DOME_ABSOLUTE_POSITION,
                    azimuth,
                )
                .await?;
        }

        let client = self.client.read().await;
        client
            .wait_for_property_not_busy(&self.device_name, ABS_DOME_POSITION, timeout_duration)
            .await
            .map_err(|e| IndiError::Failed {
                what: format!("Dome slew to azimuth {:.1} degrees", azimuth),
                cause: Box::new(e),
            })
    }

    /// Sync dome to current azimuth
    pub async fn sync_to_azimuth(&self, azimuth: f64) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_number(&self.device_name, DOME_SYNC, DOME_SYNC_VALUE, azimuth)
            .await
    }

    pub async fn open_shutter(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_switch(&self.device_name, DOME_SHUTTER, SHUTTER_OPEN, true)
            .await?;
        *self.last_shutter_command.write().await = Some(IndiShutterStatus::Opening);
        Ok(())
    }

    pub async fn close_shutter(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_switch(&self.device_name, DOME_SHUTTER, SHUTTER_CLOSE, true)
            .await?;
        *self.last_shutter_command.write().await = Some(IndiShutterStatus::Closing);
        Ok(())
    }

    pub async fn open_shutter_with_timeout(&self, timeout: Option<Duration>) -> IndiResult<()> {
        // Read config outside the closure - async-friendly
        let timeout_duration = if let Some(t) = timeout {
            t
        } else {
            let client = self.client.read().await;
            // Use dome slew timeout for shutter operations (they can be slow)
            Duration::from_secs(client.timeout_config().dome_slew_timeout_secs)
        };

        {
            let mut client = self.client.write().await;
            client
                .set_switch(&self.device_name, DOME_SHUTTER, SHUTTER_OPEN, true)
                .await?;
        }
        *self.last_shutter_command.write().await = Some(IndiShutterStatus::Opening);

        let client = self.client.read().await;
        client
            .wait_for_property_not_busy(&self.device_name, DOME_SHUTTER, timeout_duration)
            .await
            .map_err(|e| IndiError::Failed {
                what: "Dome shutter open operation".to_string(),
                cause: Box::new(e),
            })
    }

    pub async fn close_shutter_with_timeout(&self, timeout: Option<Duration>) -> IndiResult<()> {
        // Read config outside the closure - async-friendly
        let timeout_duration = if let Some(t) = timeout {
            t
        } else {
            let client = self.client.read().await;
            // Use dome slew timeout for shutter operations (they can be slow)
            Duration::from_secs(client.timeout_config().dome_slew_timeout_secs)
        };

        {
            let mut client = self.client.write().await;
            client
                .set_switch(&self.device_name, DOME_SHUTTER, SHUTTER_CLOSE, true)
                .await?;
        }
        *self.last_shutter_command.write().await = Some(IndiShutterStatus::Closing);

        let client = self.client.read().await;
        client
            .wait_for_property_not_busy(&self.device_name, DOME_SHUTTER, timeout_duration)
            .await
            .map_err(|e| IndiError::Failed {
                what: "Dome shutter close operation".to_string(),
                cause: Box::new(e),
            })
    }

    /// What the dome's standard properties say now.
    pub async fn reading(&self) -> IndiDomeReading {
        let client = self.client.read().await;
        IndiDomeReading::read(&client, &self.device_name).await
    }

    pub async fn get_shutter_status(&self) -> IndiShutterStatus {
        let reading = self.reading().await;
        let is_open = reading.shutter_open.unwrap_or(false);
        let is_closed = reading.shutter_close.unwrap_or(false);
        let shutter_busy = reading.shutter_busy();

        if reading.shutter_state == Some(IndiPropertyState::Alert) {
            IndiShutterStatus::Error
        } else if shutter_busy && is_open && !is_closed {
            IndiShutterStatus::Opening
        } else if shutter_busy && is_closed && !is_open {
            IndiShutterStatus::Closing
        } else if shutter_busy {
            self.last_shutter_command
                .read()
                .await
                .filter(|status| {
                    matches!(
                        status,
                        IndiShutterStatus::Opening | IndiShutterStatus::Closing
                    )
                })
                .unwrap_or(IndiShutterStatus::Unknown)
        } else if is_open && !is_closed {
            IndiShutterStatus::Open
        } else if is_closed && !is_open {
            IndiShutterStatus::Closed
        } else {
            IndiShutterStatus::Unknown
        }
    }

    pub async fn is_slewing(&self) -> bool {
        let client = self.client.read().await;
        client
            .is_property_busy(&self.device_name, ABS_DOME_POSITION)
            .await
    }

    /// Abort all dome motion
    pub async fn abort_slew(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_switch(&self.device_name, DOME_ABORT_MOTION, ABORT, true)
            .await
    }

    /// Move dome clockwise (manual jog)
    pub async fn move_clockwise(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_switch(&self.device_name, DOME_MOTION, DOME_CW, true)
            .await
    }

    /// Move dome counter-clockwise (manual jog)
    pub async fn move_counter_clockwise(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_switch(&self.device_name, DOME_MOTION, DOME_CCW, true)
            .await
    }

    pub async fn find_home(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_switch(&self.device_name, DOME_GOTO, DOME_HOME, true)
            .await
    }

    pub async fn park(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_switch(&self.device_name, DOME_GOTO, DOME_PARK, true)
            .await
    }

    pub async fn unpark(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;
        // INDI uses DOME_PARK property with UNPARK element
        client
            .set_switch(&self.device_name, DOME_PARK, UNPARK, true)
            .await
    }

    pub async fn at_home(&self) -> bool {
        let client = self.client.read().await;
        client
            .get_switch(&self.device_name, DOME_GOTO, DOME_HOME)
            .await
            // Why: see the module's `unwrap_or(false)` policy — INDI switch absent → status probe returns false.
            .unwrap_or(false)
    }

    pub async fn is_parked(&self) -> bool {
        let client = self.client.read().await;
        client
            .get_switch(&self.device_name, DOME_PARK, PARK)
            .await
            // Why: see the module's `unwrap_or(false)` policy — INDI switch absent → status probe returns false.
            .unwrap_or(false)
    }

    pub async fn set_slaved(&self, slaved: bool) -> IndiResult<()> {
        let mut client = self.client.write().await;
        if slaved {
            client
                .set_switch(&self.device_name, DOME_AUTOSYNC, DOME_AUTOSYNC_ENABLE, true)
                .await
        } else {
            client
                .set_switch(
                    &self.device_name,
                    DOME_AUTOSYNC,
                    DOME_AUTOSYNC_DISABLE,
                    true,
                )
                .await
        }
    }

    pub async fn is_slaved(&self) -> bool {
        let client = self.client.read().await;
        client
            .get_switch(&self.device_name, DOME_AUTOSYNC, DOME_AUTOSYNC_ENABLE)
            .await
            // Why: see the module's `unwrap_or(false)` policy — INDI switch absent → status probe returns false.
            .unwrap_or(false)
    }

    pub async fn set_home_position(&self, azimuth: f64) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_number(&self.device_name, DOME_PARAMS, HOME_POSITION, azimuth)
            .await
    }

    pub async fn set_park_position(&self, azimuth: f64) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_number(&self.device_name, DOME_PARAMS, PARK_POSITION, azimuth)
            .await
    }

    pub async fn get_home_position(&self) -> IndiResult<f64> {
        let client = self.client.read().await;
        client
            .require_number(
                &self.device_name,
                DOME_PARAMS,
                HOME_POSITION,
                "Home position not available",
            )
            .await
    }

    pub async fn get_park_position(&self) -> IndiResult<f64> {
        let client = self.client.read().await;
        client
            .require_number(
                &self.device_name,
                DOME_PARAMS,
                PARK_POSITION,
                "Park position not available",
            )
            .await
    }
}

indi_accessory!(IndiDome);

/// What a dome's standard INDI properties say, read in one pass: the
/// azimuth, the `DOME_SHUTTER` switches and their state, home, park and
/// slaving. An element the driver has not published is `None` (or `false`).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct IndiDomeReading {
    pub azimuth: Option<f64>,
    pub azimuth_busy: bool,
    pub shutter_open: Option<bool>,
    pub shutter_close: Option<bool>,
    pub shutter_state: Option<IndiPropertyState>,
    pub at_home: bool,
    /// `DOME_PARK`/`PARK` or `DOME_GOTO`/`DOME_PARK` on.
    pub at_park: bool,
    pub autosync_enable: Option<bool>,
    pub autosync_disable: Option<bool>,
}

impl IndiDomeReading {
    pub async fn read(client: &IndiClient, device: &str) -> Self {
        let switch = |property, element| client.get_switch(device, property, element);
        Self {
            azimuth: client
                .get_number(device, ABS_DOME_POSITION, DOME_ABSOLUTE_POSITION)
                .await,
            azimuth_busy: client.is_property_busy(device, ABS_DOME_POSITION).await,
            shutter_open: switch(DOME_SHUTTER, SHUTTER_OPEN).await,
            shutter_close: switch(DOME_SHUTTER, SHUTTER_CLOSE).await,
            shutter_state: client.get_property_state(device, DOME_SHUTTER).await,
            at_home: switch(DOME_GOTO, DOME_HOME).await.unwrap_or(false),
            at_park: switch(DOME_PARK, PARK).await.unwrap_or(false)
                || switch(DOME_GOTO, DOME_PARK).await.unwrap_or(false),
            autosync_enable: switch(DOME_AUTOSYNC, DOME_AUTOSYNC_ENABLE).await,
            autosync_disable: switch(DOME_AUTOSYNC, DOME_AUTOSYNC_DISABLE).await,
        }
    }

    pub fn shutter_busy(&self) -> bool {
        self.shutter_state == Some(IndiPropertyState::Busy)
    }

    /// The shutter as its switches and their busy state show it; `None`
    /// when they do not say.
    pub fn shutter(&self) -> Option<skotiq_device::ascom::ShutterStatus> {
        use skotiq_device::ascom::ShutterStatus;
        match (self.shutter_open, self.shutter_close, self.shutter_busy()) {
            (Some(true), Some(false), true) => Some(ShutterStatus::Opening),
            (Some(false), Some(true), true) => Some(ShutterStatus::Closing),
            (Some(true), Some(false), false) => Some(ShutterStatus::Open),
            (Some(false), Some(true), false) => Some(ShutterStatus::Closed),
            _ => None,
        }
    }
}

#[async_trait::async_trait]
impl skotiq_device::DomeDriver for IndiDome {
    async fn open_shutter(&self) -> Result<(), skotiq_device::DriverError> {
        let mut client = self.client.write().await;
        Ok(client
            .set_switch(&self.device_name, DOME_SHUTTER, SHUTTER_OPEN, true)
            .await?)
    }

    async fn close_shutter(&self) -> Result<(), skotiq_device::DriverError> {
        let mut client = self.client.write().await;
        Ok(client
            .set_switch(&self.device_name, DOME_SHUTTER, SHUTTER_CLOSE, true)
            .await?)
    }

    /// A shutter whose switches do not say is reported as `Error`.
    async fn shutter_status(
        &self,
    ) -> Result<skotiq_device::ascom::ShutterStatus, skotiq_device::DriverError> {
        Ok(self
            .reading()
            .await
            .shutter()
            .unwrap_or(skotiq_device::ascom::ShutterStatus::Error))
    }

    /// INDI domes boot parked and ignore a slew until unparked, so a parked
    /// dome is unparked first.
    async fn slew_to_azimuth(&self, azimuth_deg: f64) -> Result<(), skotiq_device::DriverError> {
        let mut client = self.client.write().await;
        let parked = client
            .get_switch(&self.device_name, DOME_PARK, PARK)
            .await
            .unwrap_or(false);
        if parked {
            let _ = client
                .set_switch(&self.device_name, DOME_PARK, UNPARK, true)
                .await;
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        client
            .set_number(
                &self.device_name,
                ABS_DOME_POSITION,
                DOME_ABSOLUTE_POSITION,
                azimuth_deg,
            )
            .await
            .map_err(|e| {
                let detail = format!(
                    "Failed to slew INDI dome {} to azimuth {:.2}: {}",
                    self.device_name, azimuth_deg, e
                );
                skotiq_device::DriverError::failed(e.kind(), detail)
            })
    }

    async fn abort_slew(&self) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiDome::abort_slew(self).await?)
    }

    async fn park(&self) -> Result<(), skotiq_device::DriverError> {
        let mut client = self.client.write().await;
        Ok(client
            .set_switch(&self.device_name, DOME_PARK, PARK, true)
            .await?)
    }

    async fn find_home(&self) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiDome::find_home(self).await?)
    }

    async fn set_slaved(&self, slaved: bool) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiDome::set_slaved(self, slaved).await?)
    }

    async fn status(&self) -> Result<skotiq_device::DomeState, skotiq_device::DriverError> {
        let reading = self.reading().await;
        let azimuth = reading.azimuth.ok_or_else(|| {
            skotiq_device::DriverError::fault(format!(
                "Failed to read INDI dome azimuth for {}",
                self.device_name
            ))
        })?;
        Ok(skotiq_device::DomeState {
            azimuth,
            altitude: None,
            shutter: reading.shutter(),
            slewing: reading.azimuth_busy || reading.shutter_busy(),
            at_home: reading.at_home,
            at_park: reading.at_park,
            can_set_altitude: false,
            can_set_azimuth: true,
            can_set_shutter: reading.shutter_open.is_some() || reading.shutter_close.is_some(),
            can_slave: reading.autosync_enable.is_some() || reading.autosync_disable.is_some(),
            slaved: reading.autosync_enable.unwrap_or(false),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::IndiClient;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    async fn dome_from_fake_server(
        payload: &'static [u8],
    ) -> (IndiDome, tokio::task::JoinHandle<()>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("bind fake INDI dome server");
        let port = listener.local_addr().expect("read listener address").port();

        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.expect("accept INDI client");
            let mut buf = [0_u8; 4096];
            let _ = socket
                .read(&mut buf)
                .await
                .expect("read initial getProperties");
            socket
                .write_all(payload)
                .await
                .expect("write fake dome payload");
            loop {
                match socket.read(&mut buf).await {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {}
                }
            }
        });

        let timeout_config = crate::IndiTimeoutConfig {
            connection_timeout_secs: 1,
            ..Default::default()
        };
        let mut client = IndiClient::with_timeout_config("127.0.0.1", Some(port), timeout_config);
        client.connect().await.expect("connect fake INDI client");

        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(2);
        while client.get_property("Dome", "DOME_SHUTTER").await.is_none() {
            assert!(
                tokio::time::Instant::now() < deadline,
                "fake INDI DOME_SHUTTER property was not parsed in time"
            );
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }

        (IndiDome::new(Arc::new(RwLock::new(client)), "Dome"), server)
    }

    #[tokio::test]
    async fn test_dome_creation() {
        let client = Arc::new(RwLock::new(IndiClient::new("localhost", Some(7624))));
        let dome = IndiDome::new(client, "TestDome");
        assert_eq!(dome.device_name(), "TestDome");
    }

    #[tokio::test]
    async fn test_slew_to_azimuth_with_timeout_error_message() {
        let client = Arc::new(RwLock::new(IndiClient::new("localhost", Some(7624))));
        let dome = IndiDome::new(client, "TestDome");

        // This will fail since we're not connected
        let result = dome
            .slew_to_azimuth_with_timeout(180.0, Some(Duration::from_millis(100)))
            .await;

        assert!(result.is_err());
        if let Err(e) = result {
            // Error should mention the azimuth or that we're not connected
            assert!(
                e.to_string().contains("180")
                    || e.to_string().to_lowercase().contains("not connected")
            );
        }
    }

    #[tokio::test]
    async fn test_open_shutter_with_timeout_error_message() {
        let client = Arc::new(RwLock::new(IndiClient::new("localhost", Some(7624))));
        let dome = IndiDome::new(client, "TestDome");

        // This will fail since we're not connected
        let result = dome
            .open_shutter_with_timeout(Some(Duration::from_millis(100)))
            .await;

        assert!(result.is_err());
        if let Err(e) = result {
            // Error should mention shutter or connection
            assert!(
                e.to_string().contains("shutter")
                    || e.to_string().to_lowercase().contains("not connected")
            );
        }
    }

    #[tokio::test]
    async fn test_dome_timeout_uses_config() {
        let config = crate::IndiTimeoutConfig {
            dome_slew_timeout_secs: 600, // Custom timeout
            ..Default::default()
        };

        let client = Arc::new(RwLock::new(IndiClient::with_timeout_config(
            "localhost",
            Some(7624),
            config,
        )));
        let _dome = IndiDome::new(client.clone(), "TestDome");

        let timeout_secs = {
            let c = client.read().await;
            c.timeout_config().dome_slew_timeout_secs
        };
        assert_eq!(timeout_secs, 600);
    }

    #[tokio::test]
    async fn shutter_status_reports_opening_when_shutter_property_busy_open_switch_active() {
        let (dome, server) = dome_from_fake_server(
            br#"
<defSwitchVector device="Dome" name="DOME_SHUTTER" state="Idle" perm="rw">
  <defSwitch name="SHUTTER_OPEN">Off</defSwitch>
  <defSwitch name="SHUTTER_CLOSE">Off</defSwitch>
</defSwitchVector>
<setSwitchVector device="Dome" name="DOME_SHUTTER" state="Busy">
  <oneSwitch name="SHUTTER_OPEN">On</oneSwitch>
  <oneSwitch name="SHUTTER_CLOSE">Off</oneSwitch>
</setSwitchVector>
"#,
        )
        .await;

        assert_eq!(dome.get_shutter_status().await, IndiShutterStatus::Opening);

        drop(dome);
        server.await.expect("fake server should finish");
    }

    #[tokio::test]
    async fn shutter_status_uses_last_successful_command_when_busy_switches_are_clear() {
        let (dome, server) = dome_from_fake_server(
            br#"
<defSwitchVector device="Dome" name="DOME_SHUTTER" state="Busy" perm="rw">
  <defSwitch name="SHUTTER_OPEN">Off</defSwitch>
  <defSwitch name="SHUTTER_CLOSE">Off</defSwitch>
</defSwitchVector>
"#,
        )
        .await;

        assert_eq!(dome.get_shutter_status().await, IndiShutterStatus::Unknown);

        dome.close_shutter()
            .await
            .expect("close_shutter command should be sent to fake server");
        assert_eq!(dome.get_shutter_status().await, IndiShutterStatus::Closing);

        drop(dome);
        server.await.expect("fake server should finish");
    }
}
