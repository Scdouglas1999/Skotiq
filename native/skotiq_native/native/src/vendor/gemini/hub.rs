//! The Gemini Power & Data Hub Advanced 3 (`GeminiPowerBoxPlusAdv3`):
//! 19200 baud, `>X...#` and a line end in.
//!
//! Only the identity and version questions are answered. `>G#` starts the
//! hub's telemetry: a `*G...#` frame with every output and reading, sent on
//! the hub's own schedule. Output and dew commands get no answer; their
//! effect shows in the next frame. Every state read here is the last frame.

use super::{ask, REPLY};
use crate::catalog::NativeAccessory;
use crate::vendor::serial_link::{self, open_port, SerialLink};
use crate::vendor::serial_link::{Exchange, ReplyRule};
use async_trait::async_trait;
use skotiq_device::*;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

pub(super) const BAUD_RATE: u32 = 19200;
pub(super) const IDENTIFY: &str = ">H#\r\n";
pub(super) const IDENTITY: &str = "*HGeminiPowerBoxPlusAdv3";

/// The oldest firmware the INDI driver accepts.
const OLDEST_FIRMWARE: u32 = 308;
/// A frame older than this means the telemetry stopped, as the INDI driver
/// reads it.
const STALE_AFTER: Duration = Duration::from_secs(10);
/// How long the first frame after `>G#` may take.
const FIRST_FRAME_WAIT: Duration = Duration::from_secs(4);
const COMMAND_DEADLINE: Duration = Duration::from_secs(5);

/// One telemetry frame.
#[derive(Debug, Clone, PartialEq)]
pub(super) struct Frame {
    pub dc: [bool; 4],
    pub usb: [bool; 6],
    pub air_sensor: bool,
    pub probe: bool,
    pub dew_enabled: [bool; 2],
    /// 0 automatic, 1 manual, 2 switch.
    pub dew_mode: [u8; 2],
    pub dew_output: [f64; 2],
    pub device_temperature: f64,
    pub air_temperature: f64,
    pub humidity: f64,
    pub dew_point: f64,
    pub voltage: f64,
    pub current: f64,
    pub power: f64,
}

/// The letter that ends each field of a frame, in order.
const FIELD_ENDS: [u8; 17] = *b"DUATAMBMCCSTHDVCP";

/// A frame's payload: what follows `*G`, without the `#`.
pub(super) fn parse_frame(payload: &str) -> Option<Frame> {
    let mut fields = Vec::with_capacity(FIELD_ENDS.len());
    let mut rest = payload;
    for end in FIELD_ENDS {
        let at = rest.find(end as char)?;
        fields.push(&rest[..at]);
        rest = &rest[at + 1..];
    }
    if !rest.is_empty() {
        return None;
    }
    fn bits<const N: usize>(field: &str) -> Option<[bool; N]> {
        let bytes = field.as_bytes();
        if bytes.len() != N || !bytes.iter().all(|b| matches!(b, b'0' | b'1')) {
            return None;
        }
        Some(std::array::from_fn(|i| bytes[i] == b'1'))
    }
    let flag = |field: &str| bits::<1>(field).map(|[on]| on);
    // A field that is not a number makes the whole frame unreadable.
    let number = |field: &str| -> Option<f64> { field.parse().ok() };
    let mode = |field: &str| field.parse::<u8>().ok().filter(|m| *m <= 2);
    Some(Frame {
        dc: bits(fields[0])?,
        usb: bits(fields[1])?,
        air_sensor: flag(fields[2])?,
        probe: flag(fields[3])?,
        dew_enabled: [flag(fields[4])?, flag(fields[6])?],
        dew_mode: [mode(fields[5])?, mode(fields[7])?],
        dew_output: [number(fields[8])?, number(fields[9])?],
        device_temperature: number(fields[10])?,
        air_temperature: number(fields[11])?,
        humidity: number(fields[12])?,
        dew_point: number(fields[13])?,
        voltage: number(fields[14])?,
        current: number(fields[15])?,
        power: number(fields[16])?,
    })
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum Channel {
    /// DC output 2 to 5 (index 0 to 3).
    Dc(usize),
    /// USB port A to F (index 0 to 5).
    Usb(usize),
    /// Dew output 6 or 7 (index 0 or 1): on and off, and the duty cycle.
    Dew(usize),
    /// Dew output 6 or 7's mode.
    DewMode(usize),
    Reading(Reading),
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum Reading {
    DewOutput(usize),
    Voltage,
    Current,
    Power,
    DeviceTemperature,
    AirTemperature,
    Humidity,
    DewPoint,
}

/// The hub's switches, by index. Saved settings name them by index, so
/// entries are only ever added at the end.
const CHANNELS: [Channel; 23] = [
    Channel::Dc(0),
    Channel::Dc(1),
    Channel::Dc(2),
    Channel::Dc(3),
    Channel::Dew(0),
    Channel::Dew(1),
    Channel::Usb(0),
    Channel::Usb(1),
    Channel::Usb(2),
    Channel::Usb(3),
    Channel::Usb(4),
    Channel::Usb(5),
    Channel::DewMode(0),
    Channel::DewMode(1),
    Channel::Reading(Reading::DewOutput(0)),
    Channel::Reading(Reading::DewOutput(1)),
    Channel::Reading(Reading::Voltage),
    Channel::Reading(Reading::Current),
    Channel::Reading(Reading::Power),
    Channel::Reading(Reading::DeviceTemperature),
    Channel::Reading(Reading::AirTemperature),
    Channel::Reading(Reading::Humidity),
    Channel::Reading(Reading::DewPoint),
];

const CHANNEL_COUNT: usize = CHANNELS.len();

impl Channel {
    fn name(self) -> String {
        match self {
            Channel::Dc(i) => format!("DC {}", i + 2),
            Channel::Usb(i) => format!("USB {}", (b'A' + i as u8) as char),
            Channel::Dew(i) => format!("DEW {}", i + 6),
            Channel::DewMode(i) => format!("DEW {} mode", i + 6),
            Channel::Reading(reading) => match reading {
                Reading::DewOutput(i) => format!("DEW {} output (%)", i + 6),
                Reading::Voltage => "Input voltage (V)".to_string(),
                Reading::Current => "Output current (A)".to_string(),
                Reading::Power => "Output power (W)".to_string(),
                Reading::DeviceTemperature => "Hub temperature (C)".to_string(),
                Reading::AirTemperature => "Air temperature (C)".to_string(),
                Reading::Humidity => "Humidity (%)".to_string(),
                Reading::DewPoint => "Dew point (C)".to_string(),
            },
        }
    }

    fn description(self) -> &'static str {
        match self {
            Channel::Dc(_) => "12 V DC output",
            Channel::Usb(_) => "USB port power",
            Channel::Dew(_) => "Dew heater output: on or off, and its duty cycle in percent",
            Channel::DewMode(_) => "Dew heater mode: 0 automatic, 1 manual duty cycle, 2 switch",
            Channel::Reading(Reading::DewOutput(_)) => "Duty cycle the dew heater runs at",
            Channel::Reading(Reading::AirTemperature | Reading::Humidity | Reading::DewPoint) => {
                "Reading of the hub's air sensor"
            }
            Channel::Reading(_) => "Reading of the hub",
        }
    }

    /// `(min, max, step)`.
    fn range(self) -> (f64, f64, f64) {
        match self {
            Channel::Dc(_) | Channel::Usb(_) => (0.0, 1.0, 1.0),
            Channel::Dew(_) => (0.0, 100.0, 10.0),
            Channel::DewMode(_) => (0.0, 2.0, 1.0),
            Channel::Reading(Reading::DewOutput(_) | Reading::Humidity) => (0.0, 100.0, 1.0),
            Channel::Reading(Reading::Voltage) => (0.0, 30.0, 0.01),
            Channel::Reading(Reading::Current) => (0.0, 30.0, 0.01),
            Channel::Reading(Reading::Power) => (0.0, 500.0, 0.01),
            Channel::Reading(_) => (-50.0, 100.0, 0.1),
        }
    }

    fn reading(self, frame: &Frame) -> f64 {
        let Channel::Reading(reading) = self else {
            return 0.0;
        };
        match reading {
            Reading::DewOutput(i) => frame.dew_output[i],
            Reading::Voltage => frame.voltage,
            Reading::Current => frame.current,
            Reading::Power => frame.power,
            Reading::DeviceTemperature => frame.device_temperature,
            Reading::AirTemperature => frame.air_temperature,
            Reading::Humidity => frame.humidity,
            Reading::DewPoint => frame.dew_point,
        }
    }
}

#[derive(Default)]
struct Telemetry {
    last: Option<(Instant, Frame)>,
    heard: Vec<u8>,
    /// Duty cycles last written, which a frame shows only while the output
    /// is on.
    dew_setpoint: [f64; 2],
}

pub struct GeminiPowerHub {
    name: String,
    port_name: String,
    link: SerialLink,
    connected: AtomicBool,
    telemetry: Mutex<Telemetry>,
}

impl std::fmt::Debug for GeminiPowerHub {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("GeminiPowerHub")
            .field("name", &self.name)
            .field("port_name", &self.port_name)
            .finish()
    }
}

impl GeminiPowerHub {
    pub fn new(name: String, port_name: String) -> Self {
        Self {
            name,
            port_name,
            link: SerialLink::new(),
            connected: AtomicBool::new(false),
            telemetry: Mutex::new(Telemetry::default()),
        }
    }

    fn telemetry(&self) -> std::sync::MutexGuard<'_, Telemetry> {
        self.telemetry.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn require_connected(&self) -> Result<(), DriverError> {
        if self.connected.load(Ordering::SeqCst) {
            Ok(())
        } else {
            Err(DriverError::NotConnected)
        }
    }

    /// Takes in what the hub has sent and keeps its newest complete frame.
    fn pump(&self) -> Result<(), DriverError> {
        let heard = self.link.exchange(|io| io.read_available())?;
        let mut telemetry = self.telemetry();
        telemetry.heard.extend(heard);
        while let Some(end) = telemetry.heard.iter().position(|b| *b == REPLY.terminator) {
            let message: Vec<u8> = telemetry.heard.drain(..=end).collect();
            let message = String::from_utf8_lossy(&message[..message.len() - 1]);
            let message = message.trim();
            let Some(payload) = message.strip_prefix("*G") else {
                continue;
            };
            match parse_frame(payload) {
                Some(frame) => telemetry.last = Some((Instant::now(), frame)),
                None => tracing::debug!(
                    "Gemini hub on {} sent a frame Skotiq cannot read: {message:?}",
                    self.port_name
                ),
            }
        }
        Ok(())
    }

    /// The newest frame, read in first.
    fn frame(&self) -> Result<Frame, DriverError> {
        self.require_connected()?;
        self.pump()?;
        self.telemetry()
            .last
            .as_ref()
            .map(|(_, frame)| frame.clone())
            .ok_or_else(|| {
                DriverError::SdkError(format!(
                    "The Gemini hub on {} has sent no telemetry yet",
                    self.port_name
                ))
            })
    }

    fn frame_age(&self) -> Option<Duration> {
        self.telemetry().last.as_ref().map(|(at, _)| at.elapsed())
    }

    fn send(&self, command: &str) -> Result<(), DriverError> {
        self.require_connected()?;
        // A frame that arrives meanwhile is read before the write.
        self.pump()?;
        super::send(&self.link, &format!("{command}\r\n"))
    }

    /// Asks for telemetry and waits for the first frame.
    fn start_telemetry(&self) -> Result<(), DriverError> {
        super::send(&self.link, ">G#\r\n")?;
        let started = Instant::now();
        let before = self.frame_age();
        loop {
            self.pump()?;
            let fresh = match (before, self.frame_age()) {
                (_, None) => false,
                (None, Some(_)) => true,
                (Some(before), Some(now)) => now < before,
            };
            if fresh {
                return Ok(());
            }
            if started.elapsed() > FIRST_FRAME_WAIT {
                return Err(DriverError::Timeout(format!(
                    "The Gemini hub on {} sent no telemetry after >G#",
                    self.port_name
                )));
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    fn handshake(&self) -> Result<u32, DriverError> {
        let mut identity = None;
        for _ in 0..3 {
            match self
                .link
                .exchange(|io| ask_past_telemetry(io, IDENTIFY, Duration::from_secs(2)))
            {
                Ok(reply) => {
                    identity = Some(reply);
                    break;
                }
                Err(e) => tracing::debug!("Gemini hub {}: {e}", self.port_name),
            }
        }
        let identity = identity.ok_or_else(|| {
            DriverError::SdkError(format!("No Gemini hub answered on {}", self.port_name))
        })?;
        if identity.trim() != IDENTITY {
            return Err(DriverError::SdkError(format!(
                "The device on {} answered {identity:?}, not as a Gemini hub",
                self.port_name
            )));
        }
        let version = self
            .link
            .exchange(|io| ask_past_telemetry(io, ">V#\r\n", COMMAND_DEADLINE))?;
        let firmware: u32 = super::value_after(version.trim(), "*V")?;
        if firmware < OLDEST_FIRMWARE {
            return Err(DriverError::SdkError(format!(
                "The Gemini hub on {} runs firmware {firmware}; Skotiq needs {OLDEST_FIRMWARE} or later. Update it with Gemini's firmware tool, then connect again.",
                self.port_name
            )));
        }
        self.start_telemetry()?;
        Ok(firmware)
    }

    fn channel(&self, index: i32) -> Result<Channel, DriverError> {
        usize::try_from(index)
            .ok()
            .filter(|i| *i < CHANNEL_COUNT)
            .map(|i| CHANNELS[i])
            .ok_or_else(|| {
                DriverError::InvalidParameter(format!(
                    "The Gemini hub has no switch {index}; it has 0 to {}",
                    CHANNEL_COUNT - 1
                ))
            })
    }

    fn writable(&self, index: i32) -> Result<Channel, DriverError> {
        let channel = self.channel(index)?;
        if matches!(channel, Channel::Reading(_)) {
            return Err(DriverError::InvalidParameter(format!(
                "{} is a reading and cannot be set",
                channel.name()
            )));
        }
        Ok(channel)
    }
}

/// As [`ask`], passing over telemetry frames: a hub keeps sending them after
/// a disconnect, so a reconnect meets them.
fn ask_past_telemetry(
    io: &mut Exchange<'_>,
    command: &str,
    deadline: Duration,
) -> Result<String, DriverError> {
    let started = Instant::now();
    let mut reply = ask(io, command, deadline)?;
    while reply.trim().starts_with("*G") || !reply.trim().starts_with('*') {
        let left = deadline.saturating_sub(started.elapsed());
        reply = io.read_reply(&ReplyRule {
            deadline: left,
            ..REPLY
        })?;
    }
    Ok(reply)
}

#[async_trait]
impl NativeAccessory for GeminiPowerHub {
    /// Asks for the hub's identity and telemetry only: every output stays
    /// as it is.
    async fn connect(&self) -> Result<(), DriverError> {
        if self.connected.load(Ordering::SeqCst) {
            return Ok(());
        }
        let _serial_access = serial_link::serial_mount_access().await;
        let port = open_port(&self.port_name, BAUD_RATE)
            .map_err(|e| DriverError::SdkError(e.to_string()))?;
        self.link.attach(port)?;
        *self.telemetry() = Telemetry::default();
        match self.handshake() {
            Ok(firmware) => {
                tracing::info!("Gemini hub on {}: firmware {firmware}", self.port_name);
                self.connected.store(true, Ordering::SeqCst);
                Ok(())
            }
            Err(e) => {
                self.link.detach()?;
                Err(e)
            }
        }
    }
}

#[async_trait]
impl AccessoryDriver for GeminiPowerHub {
    /// Closes the port and sends nothing: the outputs stay as they are.
    async fn disconnect(&self) -> Result<(), DriverError> {
        self.connected.store(false, Ordering::SeqCst);
        self.link.detach()
    }

    /// Whether the telemetry is fresh. When it went stale the hub is asked
    /// to restart it once, as the INDI driver does.
    async fn heartbeat(&self) -> Result<(), DriverError> {
        self.require_connected()?;
        self.pump()?;
        if self.frame_age().is_some_and(|age| age <= STALE_AFTER) {
            return Ok(());
        }
        tracing::info!(
            "The Gemini hub on {} has sent no telemetry for {} s; asking it to restart",
            self.port_name,
            STALE_AFTER.as_secs()
        );
        self.start_telemetry()
    }
}

#[async_trait]
impl SwitchDriver for GeminiPowerHub {
    async fn count(&self) -> Result<i32, DriverError> {
        Ok(CHANNEL_COUNT as i32)
    }

    async fn switch_name(&self, index: i32) -> Result<String, DriverError> {
        Ok(self.channel(index)?.name())
    }

    async fn switch_description(&self, index: i32) -> Result<String, DriverError> {
        Ok(self.channel(index)?.description().to_string())
    }

    async fn can_write(&self, index: i32) -> Result<bool, DriverError> {
        Ok(!matches!(self.channel(index)?, Channel::Reading(_)))
    }

    async fn state(&self, index: i32) -> Result<bool, DriverError> {
        let channel = self.channel(index)?;
        let frame = self.frame()?;
        Ok(match channel {
            Channel::Dc(i) => frame.dc[i],
            Channel::Usb(i) => frame.usb[i],
            Channel::Dew(i) => frame.dew_enabled[i],
            Channel::DewMode(i) => frame.dew_mode[i] != 0,
            Channel::Reading(_) => channel.reading(&frame) > channel.range().0,
        })
    }

    async fn set_state(&self, index: i32, on: bool) -> Result<(), DriverError> {
        let command = match self.writable(index)? {
            Channel::Dc(i) => format!(">{}{}#", if on { 'O' } else { 'C' }, i + 2),
            Channel::Usb(i) => format!(">{}{}#", if on { 'O' } else { 'C' }, i + 6),
            Channel::Dew(i) => format!(">Z{}{}#", i + 1, u8::from(on)),
            Channel::DewMode(i) => format!(">M{}{}#", i + 1, u8::from(on)),
            Channel::Reading(_) => unreachable!("writable() refuses readings"),
        };
        self.send(&command)
    }

    async fn value(&self, index: i32) -> Result<f64, DriverError> {
        let channel = self.channel(index)?;
        let frame = self.frame()?;
        Ok(match channel {
            Channel::Dc(i) => f64::from(u8::from(frame.dc[i])),
            Channel::Usb(i) => f64::from(u8::from(frame.usb[i])),
            Channel::Dew(i) if frame.dew_enabled[i] => frame.dew_output[i],
            Channel::Dew(i) => self.telemetry().dew_setpoint[i],
            Channel::DewMode(i) => f64::from(frame.dew_mode[i]),
            Channel::Reading(_) => channel.reading(&frame),
        })
    }

    async fn set_value(&self, index: i32, value: f64) -> Result<(), DriverError> {
        let channel = self.writable(index)?;
        let (min, max, step) = channel.range();
        if !(min..=max).contains(&value) {
            return Err(DriverError::InvalidParameter(format!(
                "{} takes {min} to {max}, not {value}",
                channel.name()
            )));
        }
        match channel {
            Channel::Dew(i) => {
                let percent = ((value / step).round() * step) as u32;
                self.send(&format!(">{}{percent}#", if i == 0 { 'X' } else { 'Y' }))?;
                self.telemetry().dew_setpoint[i] = f64::from(percent);
                Ok(())
            }
            Channel::DewMode(i) => {
                let mode = value.round() as u8;
                self.send(&format!(">M{}{mode}#", i + 1))
            }
            _ => self.set_state(index, value >= 0.5).await,
        }
    }

    async fn min_value(&self, index: i32) -> Result<f64, DriverError> {
        Ok(self.channel(index)?.range().0)
    }

    async fn max_value(&self, index: i32) -> Result<f64, DriverError> {
        Ok(self.channel(index)?.range().1)
    }

    async fn step(&self, index: i32) -> Result<f64, DriverError> {
        Ok(self.channel(index)?.range().2)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_frame_is_read_field_by_field() {
        let frame = parse_frame("1000D110000U1A1T0A1M1B2M0C40C24.5S8.2T71.0H3.2D12.40V1.25C15.50P")
            .expect("frame");
        assert_eq!(frame.dc, [true, false, false, false]);
        assert_eq!(frame.usb, [true, true, false, false, false, false]);
        assert!(frame.air_sensor && frame.probe);
        assert_eq!(frame.dew_enabled, [false, true]);
        assert_eq!(frame.dew_mode, [1, 2]);
        assert_eq!(frame.dew_output, [0.0, 40.0]);
        assert_eq!(frame.voltage, 12.4);
        assert_eq!(frame.power, 15.5);
        assert!(parse_frame("1000D110000U1A1T").is_none());
        assert!(
            parse_frame("10x0D110000U1A1T0A1M1B2M0C40C24.5S8.2T71.0H3.2D12.40V1.25C15.50P")
                .is_none()
        );
    }
}
