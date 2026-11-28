//! Gemini devices: the port scan and one session per driver.

use super::gemini_fakes::{self, FocuserState};
use super::sessions::{scan_list, scan_transcript};
use super::{check_transcript, FakeMount};
use crate::vendor::gemini::{self, GeminiFocuser};
use skotiq_device::*;
use std::sync::{Arc, Mutex};

fn found(found: Vec<gemini::GeminiInfo>) -> Vec<String> {
    found
        .into_iter()
        .map(|d| {
            format!(
                "port={} kind={:?} name={:?} firmware={:?} baud={}",
                d.port, d.kind, d.name, d.firmware, d.baud_rate
            )
        })
        .collect()
}

/// A device on a CH340 port that is not a Gemini one answers the first
/// question with something else and is asked nothing more.
fn other_device() -> super::Responder {
    Box::new(|_, _| b"E#".to_vec())
}

#[test]
fn gemini_scan() {
    let silent = FakeMount::spawn(b'#', super::fakes::silent());
    let other = FakeMount::spawn(b'#', other_device());
    let focuser = FakeMount::spawn(b'#', gemini_fakes::focuser(Arc::default()));
    let fakes = [
        ("silent", &silent),
        ("other-device", &other),
        ("focuser", &focuser),
    ];
    let found = found(gemini::scan_port_list(scan_list(&fakes)));
    check_transcript("gemini_scan", &scan_transcript(&fakes, found));
}

#[tokio::test]
async fn gemini_focuser_session() {
    let state = Arc::new(Mutex::new(FocuserState::default()));
    let fake = FakeMount::spawn(b'#', gemini_fakes::focuser(state.clone()));
    let mut focuser = GeminiFocuser::new(
        "native:gemini_focuser:pty:9600".to_string(),
        "Gemini focuser".to_string(),
        fake.path.clone(),
    );
    let _ = step!(fake, "connect", focuser.connect().await);
    fake.mark(&format!(
        "  max={} step_size={} absolute={} can_halt={}",
        focuser.get_max_position().await,
        focuser.get_step_size().await,
        focuser.is_absolute().await,
        focuser.can_halt().await,
    ));
    let _ = step!(fake, "get_position", focuser.get_position().await);
    let _ = step!(fake, "get_temperature", focuser.get_temperature().await);
    let _ = step!(fake, "move_to(6000)", focuser.move_to(6000).await);
    while step!(fake, "is_moving", focuser.is_moving().await).unwrap_or(false) {}
    let _ = step!(fake, "get_position", focuser.get_position().await);
    let _ = step!(
        fake,
        "move_relative(-800)",
        focuser.move_relative(-800).await
    );
    let _ = step!(fake, "is_moving", focuser.is_moving().await);
    let _ = step!(fake, "halt", focuser.halt().await);
    let _ = step!(fake, "get_position", focuser.get_position().await);
    let _ = step!(fake, "move_to(60001)", focuser.move_to(60001).await);
    let _ = step!(fake, "move_to(-1)", focuser.move_to(-1).await);
    let _ = step!(fake, "heartbeat", FocuserDriver::heartbeat(&focuser).await);
    let _ = step!(fake, "disconnect", focuser.disconnect().await);
    let _ = step!(fake, "get_position", focuser.get_position().await);
    check_transcript("gemini_focuser_session", &fake.lines());
}

/// Without a temperature probe the focuser reports no temperature rather
/// than the controller's placeholder.
#[tokio::test]
async fn a_gemini_focuser_without_a_probe_reports_no_temperature() {
    let state = Arc::new(Mutex::new(FocuserState {
        has_probe: false,
        ..FocuserState::default()
    }));
    let fake = FakeMount::spawn(b'#', gemini_fakes::focuser(state));
    let mut focuser = GeminiFocuser::new("id".into(), "name".into(), fake.path.clone());
    focuser.connect().await.expect("connect");
    assert_eq!(focuser.get_temperature().await.expect("temperature"), None);
}
