//! Scripted Gemini Astro devices: the focuser (myFocuserPro2 protocol), the
//! motorized flat panels and the Power & Data Hub Advanced 3.
//!
//! The replies follow what the upstream INDI drivers (`indi_myfocuserpro2_focus`,
//! `indi_gemini_flatpanel`, `indi_gemini_pbh`) send and parse; none of this
//! was checked against the hardware. Motion advances per status read, not per
//! second, so a transcript is the same on every run; [`FakeMount::spawn_ticking`]
//! adds the hub's own telemetry broadcast for runs against the INDI drivers.
//!
//! [`FakeMount::spawn_ticking`]: super::FakeMount::spawn_ticking

use super::Responder;
use std::sync::{Arc, Mutex};
use std::time::Duration;

fn text(command: &[u8]) -> String {
    String::from_utf8_lossy(command)
        .trim_matches(|c: char| c.is_ascii_whitespace())
        .to_string()
}

// Focuser

/// What the focuser holds between commands.
pub(super) struct FocuserState {
    pub position: u32,
    pub target: u32,
    pub max_position: u32,
    pub temperature_c: f64,
    pub has_probe: bool,
    pub reverse: bool,
    pub backlash_in_enabled: bool,
    pub backlash_in_steps: u32,
    pub backlash_out_enabled: bool,
    pub backlash_out_steps: u32,
    /// Steps covered per position or motion read while moving.
    pub steps_per_read: u32,
    pub firmware: u32,
}

impl Default for FocuserState {
    fn default() -> Self {
        Self {
            position: 5000,
            target: 5000,
            max_position: 60000,
            temperature_c: 12.5,
            has_probe: true,
            reverse: false,
            backlash_in_enabled: false,
            backlash_in_steps: 0,
            backlash_out_enabled: false,
            backlash_out_steps: 0,
            steps_per_read: 400,
            firmware: 310,
        }
    }
}

impl FocuserState {
    fn advance(&mut self) {
        let step = self.steps_per_read;
        if self.position < self.target {
            self.position = (self.position + step).min(self.target);
        } else if self.position > self.target {
            self.position = self.position.saturating_sub(step).max(self.target);
        }
    }
}

/// A focuser speaking the myFocuserPro2 protocol: `:NN<argument>#` in,
/// `<letter><value>#` out, nothing back for moves, halts and settings.
pub(super) fn focuser(state: Arc<Mutex<FocuserState>>) -> Responder {
    Box::new(move |command, _baud| {
        let command = text(command);
        let Some(body) = command.strip_prefix(':').and_then(|c| c.strip_suffix('#')) else {
            return Vec::new();
        };
        if body.len() < 2 {
            return Vec::new();
        }
        let (code, argument) = body.split_at(2);
        let mut s = state.lock().unwrap();
        let reply = match code {
            "03" => format!("F{}#", s.firmware),
            "00" => {
                s.advance();
                format!("P{}#", s.position)
            }
            "01" => {
                s.advance();
                format!("I{}#", u8::from(s.position != s.target))
            }
            "05" => {
                if let Ok(target) = argument.parse::<u32>() {
                    s.target = target.min(s.max_position);
                }
                String::new()
            }
            "27" => {
                s.target = s.position;
                String::new()
            }
            "31" => {
                if let Ok(position) = argument.parse::<u32>() {
                    s.position = position;
                    s.target = position;
                }
                String::new()
            }
            "06" => format!("Z{:.2}#", s.temperature_c),
            "08" => format!("M{}#", s.max_position),
            "07" => {
                if let Ok(max) = argument.parse::<u32>() {
                    s.max_position = max;
                }
                String::new()
            }
            "11" => "O0#".to_string(),
            "13" => format!("R{}#", u8::from(s.reverse)),
            "14" => {
                s.reverse = argument == "1";
                String::new()
            }
            "29" => "S1#".to_string(),
            "24" => "10#".to_string(),
            "26" => "B0#".to_string(),
            "43" => "C2#".to_string(),
            "37" => "D0#".to_string(),
            "74" => format!("4{}#", u8::from(s.backlash_in_enabled)),
            "76" => format!("5{}#", u8::from(s.backlash_out_enabled)),
            "78" => format!("6{}#", s.backlash_in_steps),
            "80" => format!("7{}#", s.backlash_out_steps),
            "73" => {
                s.backlash_in_enabled = argument == "1";
                String::new()
            }
            "75" => {
                s.backlash_out_enabled = argument == "1";
                String::new()
            }
            "77" => {
                if let Ok(steps) = argument.parse::<u32>() {
                    s.backlash_in_steps = steps;
                }
                String::new()
            }
            "79" => {
                if let Ok(steps) = argument.parse::<u32>() {
                    s.backlash_out_steps = steps;
                }
                String::new()
            }
            "83" => format!("c{}#", u8::from(s.has_probe)),
            // Settings the fake takes without keeping: temperature unit,
            // coefficient, coil power, display, home, step mode, speed,
            // temperature compensation.
            _ => String::new(),
        };
        reply.into_bytes()
    })
}

// Flat panels

/// Which firmware the panel runs, by the name it answers `>H#` with.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum PanelModel {
    /// `GeminiFlatPanel`: motorized cover, brightness modes, open and close
    /// answer when the cover arrives.
    Rev2,
    /// `GeminiFlatPanelPro`: motorized cover, open and close answer at once
    /// and the status shows the cover moving.
    Pro,
    /// `GeminiFlatPanelLite`: no cover.
    Lite,
}

impl PanelModel {
    fn identity(self) -> &'static str {
        match self {
            PanelModel::Rev2 => "GeminiFlatPanel",
            PanelModel::Pro => "GeminiFlatPanelPro",
            PanelModel::Lite => "GeminiFlatPanelLite",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Cover {
    Closed,
    Open,
    /// Travelling toward open (`true`) or closed, this many status reads
    /// from arriving.
    Moving(bool, u32),
}

pub(super) struct PanelState {
    pub model: PanelModel,
    pub cover: Cover,
    pub light_on: bool,
    pub brightness: u32,
    pub high_mode: bool,
    pub firmware: u32,
    /// Rev2: how long an open or close takes before its answer.
    pub travel: Duration,
    /// Pro: status reads a cover move lasts.
    pub travel_reads: u32,
}

impl PanelState {
    pub(super) fn new(model: PanelModel) -> Self {
        Self {
            model,
            cover: Cover::Closed,
            light_on: false,
            brightness: 0,
            high_mode: false,
            firmware: match model {
                PanelModel::Lite => 205,
                _ => 402,
            },
            travel: Duration::ZERO,
            travel_reads: 2,
        }
    }

    fn cover_digit(&mut self) -> u8 {
        match self.cover {
            Cover::Closed => 1,
            Cover::Open => 2,
            Cover::Moving(opening, 0) => {
                self.cover = if opening { Cover::Open } else { Cover::Closed };
                0
            }
            Cover::Moving(opening, left) => {
                self.cover = Cover::Moving(opening, left - 1);
                0
            }
        }
    }
}

/// A flat panel speaking `>X#` / `>X<value>#` in, `*X...#` out.
pub(super) fn flat_panel(state: Arc<Mutex<PanelState>>) -> Responder {
    Box::new(move |command, _baud| {
        let command = text(command);
        let Some(body) = command.strip_prefix('>').and_then(|c| c.strip_suffix('#')) else {
            return Vec::new();
        };
        let mut chars = body.chars();
        let Some(letter) = chars.next() else {
            return Vec::new();
        };
        let argument: String = chars.collect();
        let mut s = state.lock().unwrap();
        let motorized = s.model != PanelModel::Lite;
        let reply = match letter {
            // The first-revision ping (`>P000#`) is not answered.
            'H' if argument.is_empty() => format!("*H{}#", s.model.identity()),
            'V' => format!("*V{}#", s.firmware),
            'A' => "*A1#".to_string(),
            'J' => format!("*J{}#", s.brightness),
            'B' => match argument.parse::<u32>() {
                Ok(value) => {
                    s.brightness = value.min(255);
                    format!("*B{}#", s.brightness)
                }
                Err(_) => String::new(),
            },
            'L' => {
                s.light_on = true;
                "*L#".to_string()
            }
            'D' => {
                s.light_on = false;
                "*D#".to_string()
            }
            'Y' if s.model != PanelModel::Pro => {
                s.high_mode = argument == "1";
                String::new()
            }
            'T' => String::new(),
            'O' | 'C' if motorized => {
                let opening = letter == 'O';
                match s.model {
                    PanelModel::Pro => {
                        s.cover = Cover::Moving(opening, s.travel_reads);
                        format!("*{letter}#")
                    }
                    _ => {
                        let travel = s.travel;
                        drop(s);
                        std::thread::sleep(travel);
                        let mut s = state.lock().unwrap();
                        s.cover = if opening { Cover::Open } else { Cover::Closed };
                        if opening {
                            "*OOpened#".to_string()
                        } else {
                            "*CClosed#".to_string()
                        }
                    }
                }
            }
            'S' => {
                let motor = u8::from(matches!(s.cover, Cover::Moving(..)));
                let light = u8::from(s.light_on);
                let cover = if motorized { s.cover_digit() } else { 1 };
                match s.model {
                    PanelModel::Pro => format!("*S{motor}:{light}:{cover}#"),
                    PanelModel::Rev2 => format!("*S99{motor}{light}{cover}#"),
                    // Light, brightness mode, beep.
                    PanelModel::Lite => format!("*S{light}{}0#", u8::from(s.high_mode)),
                }
            }
            _ => String::new(),
        };
        reply.into_bytes()
    })
}

// Power & Data Hub Advanced 3

pub(super) struct HubState {
    /// DC outputs 2 to 5.
    pub dc: [bool; 4],
    /// USB ports A to F.
    pub usb: [bool; 6],
    pub dew_enabled: [bool; 2],
    /// 0 automatic, 1 manual, 2 switch.
    pub dew_mode: [u8; 2],
    pub dew_percent: [u32; 2],
    pub device_temperature_c: f64,
    pub air_temperature_c: f64,
    pub humidity_percent: f64,
    pub dew_point_c: f64,
    pub input_voltage_v: f64,
    pub output_current_a: f64,
    pub firmware: u32,
    /// Set by `>G#`: the hub broadcasts its telemetry from then on.
    pub streaming: bool,
}

impl Default for HubState {
    fn default() -> Self {
        Self {
            dc: [true, false, false, false],
            usb: [true, true, false, false, false, false],
            dew_enabled: [false, false],
            dew_mode: [1, 1],
            dew_percent: [0, 0],
            device_temperature_c: 24.5,
            air_temperature_c: 8.2,
            humidity_percent: 71.0,
            dew_point_c: 3.2,
            input_voltage_v: 12.4,
            output_current_a: 1.25,
            firmware: 309,
            streaming: false,
        }
    }
}

impl HubState {
    fn frame(&self) -> String {
        let bits = |values: &[bool]| -> String {
            values
                .iter()
                .map(|on| if *on { '1' } else { '0' })
                .collect()
        };
        let percent = |channel: usize| -> u32 {
            if self.dew_enabled[channel] {
                self.dew_percent[channel]
            } else {
                0
            }
        };
        format!(
            "*G{}D{}U1A1T{}A{}M{}B{}M{}C{}C{:.1}S{:.1}T{:.1}H{:.1}D{:.2}V{:.2}C{:.2}P#",
            bits(&self.dc),
            bits(&self.usb),
            u8::from(self.dew_enabled[0]),
            self.dew_mode[0],
            u8::from(self.dew_enabled[1]),
            self.dew_mode[1],
            percent(0),
            percent(1),
            self.device_temperature_c,
            self.air_temperature_c,
            self.humidity_percent,
            self.dew_point_c,
            self.input_voltage_v,
            self.output_current_a,
            self.input_voltage_v * self.output_current_a,
        )
    }
}

/// The hub: `>X...#` plus CRLF in. `>H#`, `>V#` and `>G#` are answered;
/// output and dew commands are not, their effect shows in the next
/// telemetry frame. An empty command is a broadcast tick. Only bytes at
/// 19200 baud are understood.
pub(super) fn power_hub(state: Arc<Mutex<HubState>>) -> Responder {
    Box::new(move |command, baud| {
        let mut s = state.lock().unwrap();
        if baud != 19200 {
            return Vec::new();
        }
        if command.is_empty() {
            return if s.streaming {
                s.frame().into_bytes()
            } else {
                Vec::new()
            };
        }
        let command = text(command);
        let Some(body) = command.strip_prefix('>').and_then(|c| c.strip_suffix('#')) else {
            return Vec::new();
        };
        let (letter, argument) = body.split_at(body.len().min(1));
        let number = argument.parse::<u32>().ok();
        let reply = match (letter, number) {
            ("H", None) => "*HGeminiPowerBoxPlusAdv3#".to_string(),
            ("V", None) => format!("*V{}#", s.firmware),
            ("G", None) => {
                s.streaming = true;
                s.frame()
            }
            ("O" | "C", Some(index @ 2..=11)) => {
                let on = letter == "O";
                let index = index as usize;
                if index <= 5 {
                    s.dc[index - 2] = on;
                } else {
                    s.usb[index - 6] = on;
                }
                String::new()
            }
            ("M", Some(code @ (10..=12 | 20..=22))) => {
                s.dew_mode[(code / 10 - 1) as usize] = (code % 10) as u8;
                String::new()
            }
            ("X", Some(percent @ 0..=100)) => {
                s.dew_percent[0] = percent;
                String::new()
            }
            ("Y", Some(percent @ 0..=100)) => {
                s.dew_percent[1] = percent;
                String::new()
            }
            ("Z", Some(code @ (10 | 11 | 20 | 21))) => {
                s.dew_enabled[(code / 10 - 1) as usize] = code % 10 == 1;
                String::new()
            }
            _ => String::new(),
        };
        reply.into_bytes()
    })
}
