//! The Gemini flat panels: 9600 baud, `>X#` or `>X<value>#` in, `*X...#`
//! out.
//!
//! Three firmwares answer the identity question `>H#`:
//! - `GeminiFlatPanel` (the motorized Standard and Plus panels, firmware 402
//!   or later): open and close answer only when the cover has arrived, and
//!   the panel answers nothing else until then.
//! - `GeminiFlatPanelPro`: open and close answer at once; the status shows
//!   the cover moving.
//! - `GeminiFlatPanelLite` (firmware 205 or later): no cover.
//!
//! The first-revision panel, which answers `>P000#` instead, is not driven.
//!
//! The Standard and Lite panels have a low and a high brightness range of
//! 0 to 255 each. As in the INDI driver they are offered as one range of
//! 0 to 511, the upper half lit in the high range.

use super::{ask, REPLY};
use crate::catalog::NativeAccessory;
use crate::vendor::serial_link::{self, open_port, Exchange, SerialLink};
use async_trait::async_trait;
use skotiq_device::ascom::{CalibratorStatus, CoverStatus};
use skotiq_device::*;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

pub(super) const BAUD_RATE: u32 = 9600;
pub(super) const IDENTIFY: &str = ">H#";

/// How long the INDI driver lets a cover take.
const COVER_TRAVEL_LIMIT: Duration = Duration::from_secs(120);
/// The Standard panel answers nothing while its cover travels; a status
/// read looks this long for the arrival.
const ARRIVAL_LOOK: Duration = Duration::from_millis(100);
const COMMAND_DEADLINE: Duration = Duration::from_secs(10);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PanelModel {
    /// The motorized Standard and Plus panels.
    Standard,
    Pro,
    /// No cover.
    Lite,
}

impl PanelModel {
    /// The model whose identity reply this is (without the `#`).
    pub(super) fn from_identity(reply: &str) -> Option<Self> {
        match reply.trim() {
            "*HGeminiFlatPanel" => Some(PanelModel::Standard),
            "*HGeminiFlatPanelPro" => Some(PanelModel::Pro),
            "*HGeminiFlatPanelLite" => Some(PanelModel::Lite),
            _ => None,
        }
    }

    pub(super) fn label(self) -> &'static str {
        match self {
            PanelModel::Standard => "Gemini Flat Panel",
            PanelModel::Pro => "Gemini Flat Panel Pro",
            PanelModel::Lite => "Gemini Flat Panel Lite",
        }
    }

    fn has_cover(self) -> bool {
        self != PanelModel::Lite
    }

    fn has_high_range(self) -> bool {
        self != PanelModel::Pro
    }

    fn max_brightness(self) -> i32 {
        if self.has_high_range() {
            511
        } else {
            255
        }
    }

    /// The oldest firmware the INDI driver accepts.
    fn oldest_firmware(self) -> Option<u32> {
        match self {
            PanelModel::Standard => Some(402),
            PanelModel::Lite => Some(205),
            PanelModel::Pro => None,
        }
    }
}

/// A Standard panel's open or close whose answer has not come yet.
#[derive(Debug)]
struct Travel {
    opening: bool,
    since: Instant,
    heard: Vec<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
struct PanelStatus {
    cover: CoverStatus,
    light_on: bool,
    moving: bool,
}

pub struct GeminiFlatPanel {
    name: String,
    port_name: String,
    link: SerialLink,
    connected: AtomicBool,
    model: Mutex<Option<PanelModel>>,
    /// Whether the panel was last set to its high range. The panel does not
    /// say, except the Lite in its status.
    high_range: AtomicBool,
    travel: Mutex<Option<Travel>>,
}

impl std::fmt::Debug for GeminiFlatPanel {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("GeminiFlatPanel")
            .field("name", &self.name)
            .field("port_name", &self.port_name)
            .finish()
    }
}

fn digit(reply: &[u8], at: usize) -> Option<u8> {
    reply
        .get(at)
        .filter(|b| b.is_ascii_digit())
        .map(|b| b - b'0')
}

fn cover_of(code: u8) -> CoverStatus {
    match code {
        0 => CoverStatus::Moving,
        1 => CoverStatus::Closed,
        2 => CoverStatus::Open,
        _ => CoverStatus::Error,
    }
}

/// The status reply of `model` (without the `#`).
fn parse_status(model: PanelModel, reply: &str) -> Option<PanelStatus> {
    let bytes = reply.as_bytes();
    if !reply.starts_with("*S") {
        return None;
    }
    let (motor, light, cover) = match model {
        PanelModel::Standard => {
            if !matches!(reply.get(2..4), Some("99" | "19")) {
                return None;
            }
            (digit(bytes, 4)?, digit(bytes, 5)?, digit(bytes, 6)?)
        }
        PanelModel::Pro => (digit(bytes, 2)?, digit(bytes, 4)?, digit(bytes, 6)?),
        PanelModel::Lite => (0, digit(bytes, 2)?, 2),
    };
    Some(PanelStatus {
        cover: if model.has_cover() {
            cover_of(cover)
        } else {
            CoverStatus::NotPresent
        },
        light_on: light == 1,
        moving: motor == 1,
    })
}

fn expect(reply: String, letter: char) -> Result<String, DriverError> {
    let mut chars = reply.chars();
    if chars.next() == Some('*') && chars.next() == Some(letter) {
        Ok(reply)
    } else {
        Err(DriverError::SdkError(format!(
            "Gemini flat panel answered {reply:?} where *{letter} was expected"
        )))
    }
}

impl GeminiFlatPanel {
    pub fn new(name: String, port_name: String) -> Self {
        Self {
            name,
            port_name,
            link: SerialLink::new(),
            connected: AtomicBool::new(false),
            model: Mutex::new(None),
            high_range: AtomicBool::new(false),
            travel: Mutex::new(None),
        }
    }

    fn model(&self) -> Result<PanelModel, DriverError> {
        if !self.connected.load(Ordering::SeqCst) {
            return Err(DriverError::NotConnected);
        }
        self.model
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .ok_or(DriverError::NotConnected)
    }

    fn travel(&self) -> std::sync::MutexGuard<'_, Option<Travel>> {
        self.travel.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Fails while a Standard panel's cover travels: the panel answers
    /// nothing until it arrives.
    fn not_travelling(&self) -> Result<(), DriverError> {
        self.settle_travel()?;
        if self.travel().is_some() {
            return Err(DriverError::SdkError(
                "The Gemini flat panel answers nothing while its cover moves; try again once it has arrived"
                    .to_string(),
            ));
        }
        Ok(())
    }

    fn command(&self, command: &str, letter: char) -> Result<String, DriverError> {
        self.not_travelling()?;
        let reply = self
            .link
            .exchange(|io| ask(io, command, COMMAND_DEADLINE))?;
        expect(reply, letter)
    }

    fn send(&self, command: &str) -> Result<(), DriverError> {
        self.not_travelling()?;
        super::send(&self.link, command)
    }

    /// Reads what a travelling Standard panel has sent, and ends the travel
    /// when the answer is complete or the cover has taken too long.
    fn settle_travel(&self) -> Result<(), DriverError> {
        let mut travel = self.travel();
        let Some(t) = travel.as_mut() else {
            return Ok(());
        };
        let heard = self.link.exchange(|io: &mut Exchange<'_>| {
            let started = Instant::now();
            let mut heard = io.read_available()?;
            while heard.is_empty() && started.elapsed() < ARRIVAL_LOOK {
                std::thread::sleep(Duration::from_millis(10));
                heard = io.read_available()?;
            }
            Ok(heard)
        })?;
        t.heard.extend(heard);
        let Some(end) = t.heard.iter().position(|b| *b == REPLY.terminator) else {
            if t.since.elapsed() > COVER_TRAVEL_LIMIT {
                *travel = None;
                tracing::warn!(
                    "The Gemini flat panel on {} did not report its cover arriving within {} s",
                    self.port_name,
                    COVER_TRAVEL_LIMIT.as_secs()
                );
            }
            return Ok(());
        };
        // The status read that follows says where the cover is.
        let answer = String::from_utf8_lossy(&t.heard[..end]).trim().to_string();
        let expected = if t.opening { "*OOpened" } else { "*CClosed" };
        if answer != expected {
            tracing::warn!(
                "The Gemini flat panel on {} ended a cover move with {answer:?}",
                self.port_name
            );
        }
        *travel = None;
        Ok(())
    }

    fn read_status(&self) -> Result<PanelStatus, DriverError> {
        let model = self.model()?;
        self.settle_travel()?;
        if self.travel().is_some() {
            return Ok(PanelStatus {
                cover: CoverStatus::Moving,
                light_on: false,
                moving: true,
            });
        }
        let reply = self.command(">S#", 'S')?;
        let mut status = parse_status(model, &reply).ok_or_else(|| {
            DriverError::SdkError(format!(
                "Gemini flat panel answered the status question with {reply:?}"
            ))
        })?;
        if model == PanelModel::Lite {
            self.high_range
                .store(reply.as_bytes().get(3) == Some(&b'1'), Ordering::SeqCst);
        }
        if status.moving && model.has_cover() {
            status.cover = CoverStatus::Moving;
        }
        Ok(status)
    }

    fn handshake(&self) -> Result<PanelModel, DriverError> {
        // Opening the port may restart the controller; ask more than once.
        let mut identity = None;
        for _ in 0..3 {
            match self
                .link
                .exchange(|io| ask(io, IDENTIFY, Duration::from_secs(2)))
            {
                Ok(reply) => {
                    identity = Some(reply);
                    break;
                }
                Err(e) => tracing::debug!("Gemini flat panel {}: {e}", self.port_name),
            }
        }
        let identity = identity.ok_or_else(|| {
            DriverError::SdkError(format!(
                "No Gemini flat panel answered on {}",
                self.port_name
            ))
        })?;
        let model = PanelModel::from_identity(&identity).ok_or_else(|| {
            DriverError::SdkError(format!(
                "The device on {} answered {identity:?}, not as a Gemini flat panel",
                self.port_name
            ))
        })?;
        let version = self
            .link
            .exchange(|io| ask(io, ">V#", COMMAND_DEADLINE))
            .and_then(|reply| expect(reply, 'V'))?;
        let firmware: u32 = super::value_after(&version, "*V")?;
        if let Some(oldest) = model.oldest_firmware() {
            if firmware < oldest {
                return Err(DriverError::SdkError(format!(
                    "The {} on {} runs firmware {firmware}; Skotiq needs {oldest} or later. Update it with Gemini's firmware tool, then connect again.",
                    model.label(),
                    self.port_name
                )));
            }
        }
        tracing::info!(
            "{} on {}: firmware {firmware}",
            model.label(),
            self.port_name
        );
        Ok(model)
    }
}

#[async_trait]
impl NativeAccessory for GeminiFlatPanel {
    /// Asks only: the light and the cover stay as they are.
    async fn connect(&self) -> Result<(), DriverError> {
        if self.connected.load(Ordering::SeqCst) {
            return Ok(());
        }
        let _serial_access = serial_link::serial_mount_access().await;
        let port = open_port(&self.port_name, BAUD_RATE)
            .map_err(|e| DriverError::SdkError(e.to_string()))?;
        self.link.attach(port)?;
        match self.handshake() {
            Ok(model) => {
                *self.model.lock().unwrap_or_else(|e| e.into_inner()) = Some(model);
                *self.travel() = None;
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
impl AccessoryDriver for GeminiFlatPanel {
    /// Closes the port and sends nothing.
    async fn disconnect(&self) -> Result<(), DriverError> {
        self.connected.store(false, Ordering::SeqCst);
        *self.travel() = None;
        self.link.detach()
    }

    /// A status read. A Standard panel whose cover travels answers nothing,
    /// so while it travels within its time the panel counts as answering.
    async fn heartbeat(&self) -> Result<(), DriverError> {
        self.read_status().map(|_| ())
    }
}

#[async_trait]
impl CoverCalibratorDriver for GeminiFlatPanel {
    async fn open_cover(&self) -> Result<(), DriverError> {
        self.move_cover(true)
    }

    async fn close_cover(&self) -> Result<(), DriverError> {
        self.move_cover(false)
    }

    /// The panels have no command that stops a cover.
    async fn halt_cover(&self) -> Result<(), DriverError> {
        Err(DriverError::NotSupported)
    }

    async fn cover_status(&self) -> Result<CoverStatus, DriverError> {
        Ok(self.read_status()?.cover)
    }

    async fn calibrator_on(&self, brightness: i32) -> Result<(), DriverError> {
        let model = self.model()?;
        let max = model.max_brightness();
        if !(0..=max).contains(&brightness) {
            return Err(DriverError::InvalidParameter(format!(
                "{} brightness {brightness} is outside 0 to {max}",
                model.label()
            )));
        }
        let high = brightness > 255;
        let raw = if high { brightness - 256 } else { brightness };
        if model.has_high_range() {
            self.send(&format!(">Y{}#", u8::from(high)))?;
            self.high_range.store(high, Ordering::SeqCst);
        }
        let set = self.command(&format!(">B{raw}#"), 'B')?;
        let taken: i32 = super::value_after(&set, "*B")?;
        if taken != raw {
            return Err(DriverError::SdkError(format!(
                "{} took brightness {taken} where {raw} was asked",
                model.label()
            )));
        }
        self.command(">L#", 'L').map(|_| ())
    }

    async fn calibrator_off(&self) -> Result<(), DriverError> {
        self.model()?;
        self.command(">D#", 'D').map(|_| ())
    }

    async fn calibrator_status(&self) -> Result<CalibratorStatus, DriverError> {
        let status = self.read_status()?;
        Ok(if self.travel().is_some() {
            CalibratorStatus::NotReady
        } else if status.light_on {
            CalibratorStatus::Ready
        } else {
            CalibratorStatus::Off
        })
    }

    async fn brightness(&self) -> Result<i32, DriverError> {
        let model = self.model()?;
        let reply = self.command(">J#", 'J')?;
        let raw: i32 = super::value_after(&reply, "*J")?;
        let high = model.has_high_range() && self.high_range.load(Ordering::SeqCst);
        Ok(if high { raw + 256 } else { raw })
    }

    async fn max_brightness(&self) -> Result<i32, DriverError> {
        Ok(self.model()?.max_brightness())
    }

    async fn status(&self) -> Result<CoverCalibratorState, DriverError> {
        let model = self.model()?;
        let status = self.read_status()?;
        let travelling = self.travel().is_some();
        Ok(CoverCalibratorState {
            cover: status.cover,
            calibrator: if travelling {
                CalibratorStatus::NotReady
            } else if status.light_on {
                CalibratorStatus::Ready
            } else {
                CalibratorStatus::Off
            },
            brightness: if travelling {
                0
            } else {
                self.brightness().await?
            },
            max_brightness: model.max_brightness(),
        })
    }
}

impl GeminiFlatPanel {
    fn move_cover(&self, opening: bool) -> Result<(), DriverError> {
        let model = self.model()?;
        if !model.has_cover() {
            return Err(DriverError::NotSupported);
        }
        let (command, letter) = if opening { (">O#", 'O') } else { (">C#", 'C') };
        match model {
            PanelModel::Standard => {
                self.send(command)?;
                *self.travel() = Some(Travel {
                    opening,
                    since: Instant::now(),
                    heard: Vec::new(),
                });
                Ok(())
            }
            _ => self.command(command, letter).map(|_| ()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_firmware_reports_its_status_in_its_own_layout() {
        let standard = parse_status(PanelModel::Standard, "*S99012").unwrap();
        assert_eq!(standard.cover, CoverStatus::Open);
        assert!(standard.light_on);
        assert!(!standard.moving);
        assert!(parse_status(PanelModel::Standard, "*S42012").is_none());

        let pro = parse_status(PanelModel::Pro, "*S1:0:0").unwrap();
        assert_eq!(pro.cover, CoverStatus::Moving);
        assert!(pro.moving);
        assert!(!pro.light_on);

        let lite = parse_status(PanelModel::Lite, "*S110").unwrap();
        assert_eq!(lite.cover, CoverStatus::NotPresent);
        assert!(lite.light_on);

        assert_eq!(
            parse_status(PanelModel::Standard, "*S99003").unwrap().cover,
            CoverStatus::Error
        );
    }

    #[test]
    fn the_identity_names_the_model() {
        assert_eq!(
            PanelModel::from_identity("*HGeminiFlatPanel"),
            Some(PanelModel::Standard)
        );
        assert_eq!(
            PanelModel::from_identity("*HGeminiFlatPanelPro"),
            Some(PanelModel::Pro)
        );
        assert_eq!(
            PanelModel::from_identity("*HGeminiFlatPanelLite"),
            Some(PanelModel::Lite)
        );
        assert_eq!(PanelModel::from_identity("*HGeminiPowerBoxPlusAdv3"), None);
    }
}
