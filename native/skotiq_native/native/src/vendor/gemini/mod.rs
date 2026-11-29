//! Gemini Astro accessories over USB serial: the focuser (myFocuserPro2
//! protocol), the motorized flat panels, and the Power & Data Hub Advanced 3.
//!
//! The wire protocols were learned from the upstream INDI drivers
//! (`indi_myfocuserpro2_focus`, `indi_gemini_flatpanel`, `indi_gemini_pbh`).
//! None of this has been run against the hardware.
//!
//! ## Discovery
//!
//! The devices sit behind a CH340 USB serial bridge (USB 1a86:7523), which
//! many other devices use too. A scan opens only ports behind it, asks each the device's own identity
//! question and nothing else (no motion, light or power command), and
//! releases the port. A port that does not answer is left as it was.

mod discovery;
mod focuser;
mod hub;
mod panel;

#[cfg(all(test, target_os = "linux"))]
pub(crate) use discovery::scan_port_list;
pub use discovery::{discover, GeminiInfo, GeminiKind};
pub use focuser::GeminiFocuser;
pub use hub::GeminiPowerHub;
pub use panel::{GeminiFlatPanel, PanelModel};

use super::serial_link::{Exchange, ReplyRule, SerialLink, REPLY_DEADLINE};
use skotiq_device::{DriverError, Vendor};
use std::time::Duration;

/// USB VID:PID of the serial bridge a Gemini device is looked for behind.
const USB_BRIDGES: [(u16, u16); 1] = [(0x1a86, 0x7523)];

pub(crate) fn vendor() -> Vendor {
    Vendor::Other("Gemini".to_string())
}

/// Every reply of the three devices ends in `#`; the hub ends its frames
/// with CRLF too, which the next read drops.
const REPLY: ReplyRule = ReplyRule {
    terminator: b'#',
    leading_framing: b"\r\n",
    deadline: REPLY_DEADLINE,
    timeout_message: "Gemini device did not answer in time",
};

/// Sends `command` and reads one reply up to `#`, without the `#`.
fn ask(io: &mut Exchange<'_>, command: &str, deadline: Duration) -> Result<String, DriverError> {
    io.discard_input()?;
    io.send(command.as_bytes())?;
    io.read_reply(&ReplyRule { deadline, ..REPLY })
}

fn query(link: &SerialLink, command: &str) -> Result<String, DriverError> {
    link.exchange(|io| ask(io, command, REPLY_DEADLINE))
}

fn send(link: &SerialLink, command: &str) -> Result<(), DriverError> {
    link.exchange(|io| io.send(command.as_bytes()))
}

/// `reply` without its leading `prefix`, parsed.
fn value_after<T: std::str::FromStr>(reply: &str, prefix: &str) -> Result<T, DriverError> {
    reply
        .strip_prefix(prefix)
        .and_then(|rest| rest.trim().parse().ok())
        .ok_or_else(|| {
            DriverError::SdkError(format!(
                "Gemini device answered {reply:?} where {prefix}<value> was expected"
            ))
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_reply_value_is_read_after_its_prefix() {
        assert_eq!(value_after::<i32>("P5000", "P").unwrap(), 5000);
        assert_eq!(value_after::<f64>("Z12.50", "Z").unwrap(), 12.5);
        assert!(value_after::<i32>("Q5000", "P").is_err());
        assert!(value_after::<i32>("P", "P").is_err());
    }
}
