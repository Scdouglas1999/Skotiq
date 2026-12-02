//! Gemini devices: the port scan and one session per driver.

use super::gemini_fakes::{self, FocuserState, HubState, PanelModel as FakeModel, PanelState};
use super::sessions::{scan_list, scan_transcript};
use super::{check_transcript, FakeMount};
use crate::catalog::NativeAccessory;
use crate::vendor::gemini::{self, GeminiFlatPanel, GeminiFocuser, GeminiPowerHub};
use skotiq_device::ascom::{CalibratorStatus, CoverStatus};
use skotiq_device::*;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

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
    let panel = |model| {
        FakeMount::spawn(
            b'#',
            gemini_fakes::flat_panel(Arc::new(Mutex::new(PanelState::new(model)))),
        )
    };
    let standard = panel(FakeModel::Rev2);
    let pro = panel(FakeModel::Pro);
    let lite = panel(FakeModel::Lite);
    let hub = FakeMount::spawn(b'#', gemini_fakes::power_hub(Arc::default()));
    let fakes = [
        ("silent", &silent),
        ("other-device", &other),
        ("focuser", &focuser),
        ("panel", &standard),
        ("panel-pro", &pro),
        ("panel-lite", &lite),
        ("hub", &hub),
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
        focuser.is_absolute().await.expect("absolute"),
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

fn panel_on(fake: &FakeMount) -> GeminiFlatPanel {
    GeminiFlatPanel::new("Gemini Flat Panel".to_string(), fake.path.clone())
}

/// Light and brightness, the part every panel shares.
async fn light_session(fake: &FakeMount, panel: &GeminiFlatPanel) {
    let _ = step!(fake, "connect", panel.connect().await);
    let _ = step!(fake, "status", panel.status().await);
    let _ = step!(fake, "calibrator_on(128)", panel.calibrator_on(128).await);
    let _ = step!(fake, "calibrator_status", panel.calibrator_status().await);
    let _ = step!(fake, "brightness", panel.brightness().await);
    let _ = step!(fake, "calibrator_on(400)", panel.calibrator_on(400).await);
    let _ = step!(fake, "brightness", panel.brightness().await);
    let _ = step!(fake, "calibrator_on(600)", panel.calibrator_on(600).await);
    let _ = step!(fake, "calibrator_off", panel.calibrator_off().await);
    let _ = step!(fake, "calibrator_status", panel.calibrator_status().await);
}

/// The Standard panel answers an open or close only once the cover is
/// there. A transcript note waits for the fake, which waits out the cover,
/// so the travel itself is in [`a_travelling_standard_panel_reads_as_moving`].
#[tokio::test]
async fn gemini_panel_session() {
    let state = Arc::new(Mutex::new(PanelState::new(FakeModel::Rev2)));
    state.lock().unwrap().travel = Duration::from_millis(200);
    let fake = FakeMount::spawn(b'#', gemini_fakes::flat_panel(state));
    let panel = panel_on(&fake);
    light_session(&fake, &panel).await;
    let _ = step!(fake, "open_cover", panel.open_cover().await);
    let _ = step!(fake, "cover_status", panel.cover_status().await);
    let _ = step!(fake, "close_cover", panel.close_cover().await);
    let _ = step!(fake, "cover_status", panel.cover_status().await);
    let _ = step!(fake, "halt_cover", panel.halt_cover().await);
    let _ = step!(fake, "heartbeat", panel.heartbeat().await);
    let _ = step!(fake, "disconnect", panel.disconnect().await);
    let _ = step!(fake, "status", panel.status().await);
    check_transcript("gemini_panel_session", &fake.lines());
}

/// While its cover travels the Standard panel answers nothing: the cover
/// reads as moving, the heartbeat holds, and a light command is refused
/// rather than sent into the silence.
#[tokio::test]
async fn a_travelling_standard_panel_reads_as_moving() {
    let state = Arc::new(Mutex::new(PanelState::new(FakeModel::Rev2)));
    state.lock().unwrap().travel = Duration::from_millis(1500);
    let fake = FakeMount::spawn(b'#', gemini_fakes::flat_panel(state));
    let panel = panel_on(&fake);
    panel.connect().await.expect("connect");
    let started = Instant::now();
    panel.open_cover().await.expect("open");
    assert_eq!(panel.cover_status().await.unwrap(), CoverStatus::Moving);
    assert!(panel.heartbeat().await.is_ok());
    assert!(panel.calibrator_on(50).await.is_err());
    assert_eq!(
        panel.calibrator_status().await.unwrap(),
        CalibratorStatus::NotReady
    );
    assert!(
        started.elapsed() < Duration::from_millis(1200),
        "the reads waited for the cover"
    );
    while panel.cover_status().await.unwrap() != CoverStatus::Open {
        assert!(
            started.elapsed() < Duration::from_secs(5),
            "the cover never arrived"
        );
    }
    let sent: Vec<String> = fake
        .lines()
        .into_iter()
        .filter(|line| line.starts_with("> "))
        .collect();
    assert_eq!(sent, ["> >H#", "> >V#", "> >O#", "> >S#"]);
}

#[tokio::test]
async fn gemini_panel_pro_session() {
    let state = Arc::new(Mutex::new(PanelState::new(FakeModel::Pro)));
    let fake = FakeMount::spawn(b'#', gemini_fakes::flat_panel(state));
    let panel = panel_on(&fake);
    light_session(&fake, &panel).await;
    let _ = step!(fake, "open_cover", panel.open_cover().await);
    while step!(fake, "cover_status", panel.cover_status().await)
        .is_ok_and(|cover| cover == CoverStatus::Moving)
    {}
    let _ = step!(fake, "close_cover", panel.close_cover().await);
    while step!(fake, "cover_status", panel.cover_status().await)
        .is_ok_and(|cover| cover == CoverStatus::Moving)
    {}
    check_transcript("gemini_panel_pro_session", &fake.lines());
}

#[tokio::test]
async fn gemini_panel_lite_session() {
    let state = Arc::new(Mutex::new(PanelState::new(FakeModel::Lite)));
    let fake = FakeMount::spawn(b'#', gemini_fakes::flat_panel(state));
    let panel = panel_on(&fake);
    light_session(&fake, &panel).await;
    let _ = step!(fake, "open_cover", panel.open_cover().await);
    let _ = step!(fake, "cover_status", panel.cover_status().await);
    check_transcript("gemini_panel_lite_session", &fake.lines());
}

/// A Standard panel on firmware older than the INDI driver accepts is
/// refused at connect, after the identity and version questions only.
#[tokio::test]
async fn an_old_standard_panel_is_refused() {
    let state = Arc::new(Mutex::new(PanelState::new(FakeModel::Rev2)));
    state.lock().unwrap().firmware = 401;
    let fake = FakeMount::spawn(b'#', gemini_fakes::flat_panel(state));
    let panel = panel_on(&fake);
    let error = panel.connect().await.expect_err("firmware 401 is refused");
    assert!(error.to_string().contains("401"), "{error}");
    let sent: Vec<String> = fake
        .lines()
        .into_iter()
        .filter(|line| line.starts_with('>'))
        .collect();
    assert_eq!(sent, ["> >H#", "> >V#"]);
}

fn hub_on(fake: &FakeMount) -> GeminiPowerHub {
    GeminiPowerHub::new("Gemini hub".to_string(), fake.path.clone())
}

/// What the hub is told. It answers only its identity, version and
/// telemetry questions, so the effect of a write is in
/// [`a_gemini_hub_reports_what_its_telemetry_says`].
#[tokio::test]
async fn gemini_hub_session() {
    let fake = FakeMount::spawn(b'#', gemini_fakes::power_hub(Arc::default()));
    let hub = hub_on(&fake);
    let _ = step!(fake, "connect", hub.connect().await);
    let count = hub.count().await.expect("count");
    for index in 0..count {
        fake.mark(&format!(
            "  switch {index}: {:?} writable={} range={}..{} step {} state={:?} value={:?}",
            hub.switch_name(index).await.unwrap(),
            hub.can_write(index).await.unwrap(),
            hub.min_value(index).await.unwrap(),
            hub.max_value(index).await.unwrap(),
            hub.step(index).await.unwrap(),
            hub.state(index).await,
            hub.value(index).await,
        ));
    }
    let _ = step!(fake, "set_state(8, true)", hub.set_state(8, true).await);
    let _ = step!(fake, "set_state(0, false)", hub.set_state(0, false).await);
    let _ = step!(fake, "set_value(4, 40)", hub.set_value(4, 40.0).await);
    let _ = step!(fake, "set_state(4, true)", hub.set_state(4, true).await);
    let _ = step!(fake, "set_value(12, 1)", hub.set_value(12, 1.0).await);
    let _ = step!(fake, "set_value(4, 140)", hub.set_value(4, 140.0).await);
    let _ = step!(fake, "set_value(16, 1)", hub.set_value(16, 1.0).await);
    let _ = step!(fake, "set_state(23, true)", hub.set_state(23, true).await);
    let _ = step!(fake, "heartbeat", hub.heartbeat().await);
    let _ = step!(fake, "disconnect", hub.disconnect().await);
    let _ = step!(fake, "state(0)", hub.state(0).await);
    check_transcript("gemini_hub_session", &fake.lines());
}

/// A hub that keeps sending its telemetry: what it reports is what the
/// switches read.
#[tokio::test]
async fn a_gemini_hub_reports_what_its_telemetry_says() {
    let state = Arc::new(Mutex::new(HubState::default()));
    let fake = FakeMount::spawn_ticking(
        b'#',
        gemini_fakes::power_hub(state.clone()),
        Some(Duration::from_millis(200)),
    );
    let hub = hub_on(&fake);
    hub.connect().await.expect("connect");
    assert!(!hub.state(8).await.unwrap(), "USB C starts off");
    hub.set_state(8, true).await.unwrap();
    hub.set_value(4, 40.0).await.unwrap();
    hub.set_state(4, true).await.unwrap();
    let started = Instant::now();
    while !(hub.state(8).await.unwrap() && hub.value(4).await.unwrap() == 40.0) {
        assert!(
            started.elapsed() < Duration::from_secs(3),
            "no frame showed the writes"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(hub.value(14).await.unwrap(), 40.0, "DEW 6 output");
    state.lock().unwrap().input_voltage_v = 11.8;
    let started = Instant::now();
    while hub.value(16).await.unwrap() != 11.8 {
        assert!(
            started.elapsed() < Duration::from_secs(3),
            "the voltage never updated"
        );
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(hub.heartbeat().await.is_ok());
}

/// A hub left sending telemetry (a disconnect does not stop it) is still
/// found by the scan and connects.
#[tokio::test]
async fn a_hub_already_sending_telemetry_is_found_and_connects() {
    let state = Arc::new(Mutex::new(HubState {
        streaming: true,
        ..HubState::default()
    }));
    let fake = FakeMount::spawn_ticking(
        b'#',
        gemini_fakes::power_hub(state),
        Some(Duration::from_millis(20)),
    );
    let ports = vec![serialport::SerialPortInfo {
        port_name: fake.path.clone(),
        port_type: serialport::SerialPortType::Unknown,
    }];
    let found = tokio::task::spawn_blocking(move || gemini::scan_port_list(ports))
        .await
        .unwrap();
    assert_eq!(found.len(), 1, "{found:?}");
    assert_eq!(found[0].kind, gemini::GeminiKind::PowerHub);
    assert_eq!(found[0].baud_rate, 19200);
    let hub = hub_on(&fake);
    hub.connect().await.expect("connect to a streaming hub");
    assert!(hub.state(0).await.expect("DC 2"));
}

/// Each Gemini family opens the device its id names and connects to it.
#[tokio::test]
async fn every_gemini_family_opens_the_port_its_id_names() {
    use crate::catalog::{family, NativeHandle, OpenRequest};
    let focuser = FakeMount::spawn(b'#', gemini_fakes::focuser(Arc::default()));
    let panel = FakeMount::spawn(
        b'#',
        gemini_fakes::flat_panel(Arc::new(Mutex::new(PanelState::new(FakeModel::Pro)))),
    );
    let hub = FakeMount::spawn(b'#', gemini_fakes::power_hub(Arc::default()));
    for (token, kind, fake, baud) in [
        ("gemini_focuser", DeviceKind::Focuser, &focuser, 9600),
        ("gemini_panel", DeviceKind::CoverCalibrator, &panel, 9600),
        ("gemini_hub", DeviceKind::Switch, &hub, 19200),
    ] {
        let address = format!("{}:{baud}", fake.path);
        let handle = family(token, kind)
            .unwrap_or_else(|| panic!("{token} has a family"))
            .open(OpenRequest {
                address: &address,
                name: token,
                site: Arc::new(|| None),
                data_root: None,
            })
            .await
            .unwrap_or_else(|e| panic!("{token}: {e}"));
        match handle {
            NativeHandle::Focuser(mut focuser) => {
                focuser.connect().await.expect("focuser connects");
                assert_eq!(focuser.get_position().await.unwrap(), 5000);
            }
            NativeHandle::CoverCalibrator(panel) => {
                panel.connect().await.expect("panel connects");
                assert_eq!(panel.max_brightness().await.unwrap(), 255);
            }
            NativeHandle::Switch(hub) => {
                hub.connect().await.expect("hub connects");
                assert_eq!(hub.count().await.unwrap(), 23);
            }
            _ => panic!("{token} opened another kind of device"),
        }
    }
}

fn listed(fakes: &[&FakeMount]) -> Vec<serialport::SerialPortInfo> {
    fakes
        .iter()
        .map(|fake| serialport::SerialPortInfo {
            port_name: fake.path.clone(),
            port_type: serialport::SerialPortType::Unknown,
        })
        .collect()
}

/// What the mount scans wrote into `fake` after its "(identity scan
/// over)" note.
fn mount_bytes(fake: &FakeMount) -> Vec<String> {
    fake.lines()
        .into_iter()
        .skip_while(|line| line != "(identity scan over)")
        .filter(|line| line.starts_with('>'))
        .collect()
}

/// Every mount scan, over the ports the identity scan did not identify, as
/// native discovery runs them.
fn mount_scans(ports: Vec<serialport::SerialPortInfo>, identified: &[String]) -> usize {
    let ports = crate::vendor::serial_link::ports_to_probe(ports, identified);
    crate::vendor::skywatcher::scan_port_list(ports.clone()).len()
        + crate::vendor::ioptron::scan_port_list(ports.clone()).len()
        + crate::vendor::lx200::scan_port_list(ports).len()
}

/// A port that answered a Gemini identity question gets no mount probe; a
/// mount beside it is still found.
#[test]
fn a_port_a_gemini_device_answered_on_gets_no_mount_probe() {
    let focuser = FakeMount::spawn(b'#', gemini_fakes::focuser(Arc::default()));
    let panel = FakeMount::spawn(
        b'#',
        gemini_fakes::flat_panel(Arc::new(Mutex::new(PanelState::new(FakeModel::Rev2)))),
    );
    let hub = FakeMount::spawn(b'#', gemini_fakes::power_hub(Arc::default()));
    let mount = FakeMount::spawn(
        b'#',
        super::fakes::lx200(super::fakes::Lx200Flavor::OnStep, None, Arc::default()),
    );
    let all = [&focuser, &panel, &hub, &mount];
    let found = gemini::scan_port_list(listed(&all));
    assert_eq!(found.len(), 3, "{found:?}");
    let identified: Vec<String> = found
        .iter()
        .map(|d| crate::vendor::serial_link::sanitize_port_name(&d.port))
        .collect();
    for fake in all {
        fake.mark("(identity scan over)");
    }
    assert_eq!(
        mount_scans(listed(&all), &identified),
        1,
        "the mount is found"
    );
    for (name, fake) in [("focuser", &focuser), ("panel", &panel), ("hub", &hub)] {
        assert!(
            mount_bytes(fake).is_empty(),
            "the Gemini {name} got mount probes: {:?}",
            mount_bytes(fake)
        );
    }
    assert!(!mount_bytes(&mount).is_empty());
}

/// Every serial driver, connecting to a port another program holds open
/// exclusive, says so and names the likely holder.
#[tokio::test]
async fn a_connect_to_a_held_port_names_the_holder() {
    use crate::vendor::ioptron::IOptronMount;
    use crate::vendor::lx200::{Lx200Mount, Lx200MountType};
    use crate::vendor::skywatcher::SkyWatcherMount;

    let fake = FakeMount::spawn(b'#', super::fakes::silent());
    let _holder = crate::vendor::serial_link::open_port(&fake.path, 9600)
        .unwrap_or_else(|e| panic!("hold the port: {e:?}"));
    let path = || fake.path.clone();
    let results = [
        (
            "focuser",
            GeminiFocuser::new("id".into(), "focuser".into(), path())
                .connect()
                .await,
        ),
        (
            "panel",
            GeminiFlatPanel::new("panel".into(), path()).connect().await,
        ),
        (
            "hub",
            GeminiPowerHub::new("hub".into(), path()).connect().await,
        ),
        (
            "skywatcher",
            SkyWatcherMount::new_serial(
                path(),
                Some(9600),
                super::skywatcher_sessions::philadelphia(),
            )
            .connect()
            .await,
        ),
        (
            "ioptron",
            IOptronMount::new(path(), Some(9600)).connect().await,
        ),
        (
            "lx200",
            Lx200Mount::new(path(), Lx200MountType::OnStep, Some(9600))
                .connect()
                .await,
        ),
    ];
    for (driver, result) in results {
        let message = result.expect_err(driver).to_string();
        assert!(
            message.contains("is already open in another application"),
            "{driver}: {message}"
        );
    }
}

/// A port a driver holds open gets no probe from any scan. INDI drivers
/// open their port exclusive (TIOCEXCL), as this port is held here; a
/// Windows COM port is always exclusive.
#[test]
fn a_port_a_driver_holds_gets_no_probe() {
    let fake = FakeMount::spawn(b'#', gemini_fakes::focuser(Arc::default()));
    let holder = crate::vendor::serial_link::open_port(&fake.path, 9600)
        .unwrap_or_else(|e| panic!("hold the port: {e:?}"));
    fake.mark("(identity scan over)");
    let found = gemini::scan_port_list(listed(&[&fake]));
    let mounts = mount_scans(listed(&[&fake]), &[]);
    drop(holder);
    assert!(found.is_empty());
    assert_eq!(mounts, 0);
    assert!(mount_bytes(&fake).is_empty(), "{:?}", mount_bytes(&fake));
}
