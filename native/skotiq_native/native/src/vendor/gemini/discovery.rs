//! Finding Gemini devices on the serial ports behind their USB bridge.
//!
//! A port is opened at each baud rate the devices use and asked their
//! identity questions only. Once anything answers, the port is not asked
//! further: a device that answered something else is not a Gemini device,
//! and it is left alone.

use super::focuser;
use super::hub;
use super::panel::{self, PanelModel};
use super::USB_BRIDGES;
use crate::vendor::serial_link::{self, OnOpenFailure, Probe, ProbedPort, ScanPlan};
use skotiq_device::DriverError;
use std::collections::HashSet;
use std::time::Duration;

const SCAN_PLAN: ScanPlan = ScanPlan {
    protocol: "Gemini",
    baud_rates: &[focuser::BAUD_RATE, hub::BAUD_RATE],
    on_open_failure: OnOpenFailure::NextPort,
};

/// The longest identity reply, `*HGeminiFlatPanelPro#`, takes 23 ms at
/// 9600 baud.
const PROBE_SETTLE: Duration = Duration::from_millis(150);
const PROBE_REPLY_CAPACITY: usize = 32;

/// Rounds of questions a silent port gets at one baud rate: opening the port
/// may restart the device's controller, which then misses the first ones.
const ROUNDS: usize = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GeminiKind {
    Focuser,
    FlatPanel(PanelModel),
    PowerHub,
}

#[derive(Debug, Clone)]
pub struct GeminiInfo {
    pub port: String,
    pub baud_rate: u32,
    pub kind: GeminiKind,
    pub name: String,
    pub firmware: Option<String>,
}

/// Whether `port` sits behind a USB bridge Gemini devices use.
pub(super) fn behind_a_gemini_bridge(port: &serialport::SerialPortInfo) -> bool {
    match &port.port_type {
        serialport::SerialPortType::UsbPort(usb) => USB_BRIDGES.contains(&(usb.vid, usb.pid)),
        _ => false,
    }
}

/// The Gemini devices on the machine's serial ports, all but `ports_in_use`.
pub async fn discover(ports_in_use: Vec<String>) -> Result<Vec<GeminiInfo>, DriverError> {
    serial_link::run_serial_scan("Gemini", move || {
        let ports = serialport::available_ports()
            .map_err(|e| DriverError::SdkError(format!("Failed to enumerate ports: {e}")))?;
        let ports: Vec<_> = serial_link::ports_to_probe(ports, &ports_in_use)
            .into_iter()
            .filter(behind_a_gemini_bridge)
            .collect();
        tracing::info!("Gemini discovery: {} serial ports to ask", ports.len());
        Ok(scan_port_list(ports))
    })
    .await
}

/// The same scan over `ports` as given, without the USB bridge filter.
pub(crate) fn scan_port_list(ports: Vec<serialport::SerialPortInfo>) -> Vec<GeminiInfo> {
    let mut answered_otherwise = HashSet::new();
    // A hub already sending telemetry may be opened mid-frame: the tail of
    // that frame is text too, so one strange answer is not enough.
    serial_link::scan_port_list(&SCAN_PLAN, ports, |port| {
        identify(port, &mut answered_otherwise)
    })
}

fn probe(command: &str) -> Probe<'_> {
    Probe {
        command: command.as_bytes(),
        settle: PROBE_SETTLE,
        reply_capacity: PROBE_REPLY_CAPACITY,
    }
}

fn identify(
    port: &mut ProbedPort<'_>,
    answered_otherwise: &mut HashSet<String>,
) -> Option<GeminiInfo> {
    if answered_otherwise.contains(port.name) {
        return None;
    }
    let questions: &[&str] = match port.baud_rate {
        // The panel and the focuser share the rate.
        focuser::BAUD_RATE => &[panel::IDENTIFY, focuser::commands::GET_FIRMWARE],
        hub::BAUD_RATE => &[hub::IDENTIFY],
        _ => &[],
    };
    let mut strange_answers = 0;
    for _ in 0..ROUNDS {
        for question in questions {
            let Some(reply) = port.ask(&probe(question)).filter(|r| !r.is_empty()) else {
                continue;
            };
            tracing::debug!(
                "Gemini probe {question} on {} at {} baud: {reply:?}",
                port.name,
                port.baud_rate
            );
            match recognize(port, &reply) {
                Some(found) => {
                    tracing::info!(
                        "Found {} on {} at {} baud",
                        found.name,
                        port.name,
                        port.baud_rate
                    );
                    return Some(found);
                }
                // Text twice is a device answering at this rate: not a
                // Gemini one, and it is asked nothing more. Other bytes are
                // what a device makes of a question at a rate it does not
                // use.
                None if is_text(&reply) => {
                    strange_answers += 1;
                    if strange_answers >= 2 {
                        answered_otherwise.insert(port.name.to_string());
                        return None;
                    }
                }
                None => {}
            }
        }
    }
    None
}

fn is_text(reply: &str) -> bool {
    reply
        .chars()
        .all(|c| c.is_ascii_graphic() || c.is_ascii_whitespace())
}

/// The Gemini device one of the `#`-ended messages in `reply` names. A hub
/// already sending telemetry is known by its frames.
fn recognize(port: &ProbedPort<'_>, reply: &str) -> Option<GeminiInfo> {
    reply
        .split('#')
        .map(str::trim)
        .filter(|message| !message.is_empty())
        .find_map(|message| recognize_message(port, message))
}

fn recognize_message(port: &ProbedPort<'_>, reply: &str) -> Option<GeminiInfo> {
    let is_hub = reply == hub::IDENTITY
        || reply
            .strip_prefix("*G")
            .is_some_and(|payload| hub::parse_frame(payload).is_some());
    let (kind, name, firmware) = if is_hub {
        (
            GeminiKind::PowerHub,
            "Gemini Power Box Hub Advanced v3".to_string(),
            None,
        )
    } else if let Some(model) = PanelModel::from_identity(reply) {
        (
            GeminiKind::FlatPanel(model),
            model.label().to_string(),
            None,
        )
    } else {
        let firmware = focuser::firmware_of(reply)?;
        (
            GeminiKind::Focuser,
            "Gemini focuser".to_string(),
            Some(firmware.to_string()),
        )
    };
    Some(GeminiInfo {
        port: port.name.to_string(),
        baud_rate: port.baud_rate,
        kind,
        name: format!("{name} ({})", port.name),
        firmware,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serialport::{SerialPortInfo, SerialPortType, UsbPortInfo};

    fn usb(vid: u16, pid: u16) -> SerialPortInfo {
        SerialPortInfo {
            port_name: "/dev/ttyUSB0".to_string(),
            port_type: SerialPortType::UsbPort(UsbPortInfo {
                vid,
                pid,
                serial_number: None,
                manufacturer: None,
                product: None,
            }),
        }
    }

    #[test]
    fn only_ports_behind_the_ch340_bridge_are_asked() {
        assert!(behind_a_gemini_bridge(&usb(0x1a86, 0x7523)));
        // An FTDI bridge, a Prolific one, and the CH340's sibling CH9102.
        assert!(!behind_a_gemini_bridge(&usb(0x0403, 0x6001)));
        assert!(!behind_a_gemini_bridge(&usb(0x067b, 0x2303)));
        assert!(!behind_a_gemini_bridge(&usb(0x1a86, 0x55d4)));
        for port_type in [
            SerialPortType::PciPort,
            SerialPortType::BluetoothPort,
            SerialPortType::Unknown,
        ] {
            assert!(!behind_a_gemini_bridge(&SerialPortInfo {
                port_name: "/dev/ttyS0".to_string(),
                port_type,
            }));
        }
    }
}
