//! The Gemini focuser, which speaks the myFocuserPro2 protocol: 9600 baud,
//! `:NN<argument>#` in, `<letter><value>#` out. Moves, halts and settings
//! get no reply.

use super::{query, send, value_after, vendor};
use crate::vendor::serial_link::{self, open_port, SerialLink};
use async_trait::async_trait;
use skotiq_device::*;
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering};
use std::time::Duration;

pub(super) const BAUD_RATE: u32 = 9600;

pub(super) mod commands {
    pub const GET_FIRMWARE: &str = ":03#";
    pub const GET_POSITION: &str = ":00#";
    pub const IS_MOVING: &str = ":01#";
    pub const GET_TEMPERATURE: &str = ":06#";
    pub const GET_MAX_POSITION: &str = ":08#";
    pub const HAS_PROBE: &str = ":83#";
    pub const HALT: &str = ":27#";
}

/// Opening the port may restart the controller, which then misses the
/// first questions; the INDI driver asks three times as well.
pub(super) const FIRMWARE_ATTEMPTS: usize = 3;
pub(super) const FIRMWARE_DEADLINE: Duration = Duration::from_secs(2);

/// The firmware number from the reply to [`commands::GET_FIRMWARE`].
pub(super) fn firmware_of(reply: &str) -> Option<u32> {
    let digits = reply.trim().strip_prefix('F')?;
    (!digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit()))
        .then(|| digits.parse().ok())
        .flatten()
}

pub struct GeminiFocuser {
    device_id: String,
    name: String,
    port_name: String,
    link: SerialLink,
    connected: AtomicBool,
    max_position: AtomicI32,
    has_probe: AtomicBool,
}

impl std::fmt::Debug for GeminiFocuser {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("GeminiFocuser")
            .field("device_id", &self.device_id)
            .field("port_name", &self.port_name)
            .finish()
    }
}

impl GeminiFocuser {
    pub fn new(device_id: String, name: String, port_name: String) -> Self {
        Self {
            device_id,
            name,
            port_name,
            link: SerialLink::new(),
            connected: AtomicBool::new(false),
            max_position: AtomicI32::new(0),
            has_probe: AtomicBool::new(false),
        }
    }

    fn require_connected(&self) -> Result<(), DriverError> {
        if self.connected.load(Ordering::SeqCst) {
            Ok(())
        } else {
            Err(DriverError::NotConnected)
        }
    }

    fn ask_firmware(&self) -> Result<u32, DriverError> {
        let mut last = None;
        for _ in 0..FIRMWARE_ATTEMPTS {
            match self
                .link
                .exchange(|io| super::ask(io, commands::GET_FIRMWARE, FIRMWARE_DEADLINE))
            {
                Ok(reply) => match firmware_of(&reply) {
                    Some(firmware) => return Ok(firmware),
                    None => last = Some(format!("answered {reply:?}")),
                },
                Err(e) => last = Some(e.to_string()),
            }
        }
        Err(DriverError::SdkError(format!(
            "No Gemini focuser answered on {}: {}",
            self.port_name,
            last.unwrap_or_default()
        )))
    }

    fn handshake(&self) -> Result<(), DriverError> {
        let firmware = self.ask_firmware()?;
        let max: i32 = value_after(&query(&self.link, commands::GET_MAX_POSITION)?, "M")?;
        let has_probe = query(&self.link, commands::HAS_PROBE)
            .ok()
            .and_then(|reply| value_after::<u8>(&reply, "c").ok())
            .is_some_and(|probe| probe != 0);
        self.max_position.store(max, Ordering::SeqCst);
        self.has_probe.store(has_probe, Ordering::SeqCst);
        tracing::info!(
            "Gemini focuser on {}: firmware {firmware}, maximum position {max}, temperature probe {}",
            self.port_name,
            if has_probe { "present" } else { "absent" }
        );
        Ok(())
    }
}

#[async_trait]
impl DeviceDriver for GeminiFocuser {
    fn id(&self) -> &str {
        &self.device_id
    }

    fn name(&self) -> &str {
        &self.name
    }

    fn vendor(&self) -> Vendor {
        vendor()
    }

    fn is_connected(&self) -> bool {
        self.connected.load(Ordering::SeqCst)
    }

    /// Asks only: connecting never moves the focuser.
    async fn connect(&mut self) -> Result<(), DriverError> {
        if self.is_connected() {
            return Ok(());
        }
        let _serial_access = serial_link::serial_mount_access().await;
        let port = open_port(&self.port_name, BAUD_RATE)
            .map_err(|e| DriverError::SdkError(e.to_string()))?;
        self.link.attach(port)?;
        if let Err(e) = self.handshake() {
            self.link.detach()?;
            return Err(e);
        }
        self.connected.store(true, Ordering::SeqCst);
        Ok(())
    }

    /// Closes the port; a move under way carries on.
    async fn disconnect(&mut self) -> Result<(), DriverError> {
        self.connected.store(false, Ordering::SeqCst);
        self.link.detach()
    }
}

#[async_trait]
impl FocuserDriver for GeminiFocuser {
    async fn move_to(&mut self, position: i32) -> Result<(), DriverError> {
        self.require_connected()?;
        let max = self.max_position.load(Ordering::SeqCst);
        if !(0..=max).contains(&position) {
            return Err(DriverError::InvalidParameter(format!(
                "Gemini focuser position {position} is outside 0 to {max}"
            )));
        }
        send(&self.link, &format!(":05{position}#"))
    }

    async fn move_relative(&mut self, steps: i32) -> Result<(), DriverError> {
        let current = self.get_position().await?;
        let target = current.checked_add(steps).ok_or_else(|| {
            DriverError::InvalidParameter(format!(
                "Gemini focuser move from {current} by {steps} overflows"
            ))
        })?;
        self.move_to(target).await
    }

    async fn get_position(&self) -> Result<i32, DriverError> {
        self.require_connected()?;
        value_after(&query(&self.link, commands::GET_POSITION)?, "P")
    }

    async fn is_moving(&self) -> Result<bool, DriverError> {
        self.require_connected()?;
        let moving: u8 = value_after(&query(&self.link, commands::IS_MOVING)?, "I")?;
        Ok(moving != 0)
    }

    async fn halt(&mut self) -> Result<(), DriverError> {
        self.require_connected()?;
        send(&self.link, commands::HALT)
    }

    async fn get_temperature(&self) -> Result<Option<f64>, DriverError> {
        self.require_connected()?;
        if !self.has_probe.load(Ordering::SeqCst) {
            return Ok(None);
        }
        value_after(&query(&self.link, commands::GET_TEMPERATURE)?, "Z").map(Some)
    }

    async fn get_max_position(&self) -> i32 {
        self.max_position.load(Ordering::SeqCst)
    }

    /// The controller does not know its step size.
    async fn get_step_size(&self) -> f64 {
        0.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_firmware_reply_is_f_and_digits() {
        assert_eq!(firmware_of("F310"), Some(310));
        assert_eq!(firmware_of("F"), None);
        assert_eq!(firmware_of("P5000"), None);
        assert_eq!(firmware_of("F3a0"), None);
    }
}
