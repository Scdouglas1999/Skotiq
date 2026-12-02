//! The Gemini Astro focuser, flat panels and power hub through Skotiq's INDI
//! wrappers, against the upstream drivers (`indi_myfocuserpro2_focus`,
//! `indi_gemini_flatpanel`, `indi_gemini_pbh`) talking to fake devices on
//! pseudo-terminals. No hardware is involved.
//!
//! Ignored by default. The fakes are the `gemini_harness` test of
//! `skotiq_native` (see its header); start them, then an `indiserver` with
//! the three drivers on a private port inside a network namespace with only
//! loopback, then run:
//!
//! ```sh
//! INDI_PORT=<port> GEMINI_PTYS=<file the harness wrote> \
//!     cargo test -p skotiq_indi --test gemini_drivers -- --ignored --nocapture --test-threads 1
//! ```
//!
//! The hub driver asserts DTR and RTS when it opens its port, which a
//! pseudo-terminal refuses; run its `indiserver` with a preload that reports
//! those ioctls as done.

use skotiq_device::ascom::{CalibratorStatus, CoverStatus};
use skotiq_device::{CoverCalibratorDriver, DeviceDriver, FocuserDriver, SwitchDriver};
use skotiq_indi::{IndiClient, IndiCoverCalibrator, IndiFocuser, IndiSwitchDevice};
use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::RwLock;

const FOCUSER: &str = "MyFocuserPro2";
const PANEL: &str = "Gemini Flatpanel";
const HUB: &str = "Gemini Power Box Hub Advanced v3";

fn ptys() -> HashMap<String, String> {
    let path = std::env::var("GEMINI_PTYS").expect("GEMINI_PTYS names the harness's pty list");
    std::fs::read_to_string(path)
        .expect("read the pty list")
        .lines()
        .filter_map(|line| line.split_once('='))
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect()
}

async fn server() -> Arc<RwLock<IndiClient>> {
    let port: u16 = std::env::var("INDI_PORT")
        .expect("INDI_PORT names the server's port")
        .parse()
        .expect("a port number");
    let mut client = IndiClient::new("127.0.0.1", Some(port));
    client.connect().await.expect("connect to the server");
    let client = Arc::new(RwLock::new(client));
    for device in [FOCUSER, PANEL, HUB] {
        wait_for(&format!("{device} to be defined"), 20, || {
            let client = client.clone();
            async move {
                client
                    .read()
                    .await
                    .has_property(device, "DEVICE_PORT")
                    .await
            }
        })
        .await;
    }
    client
}

async fn wait_for<F, Fut>(what: &str, seconds: u64, mut check: F)
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = bool>,
{
    let deadline = tokio::time::Instant::now() + Duration::from_secs(seconds);
    while !check().await {
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for {what}"
        );
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

async fn point_at(client: &Arc<RwLock<IndiClient>>, device: &str, pty: &str) {
    client
        .write()
        .await
        .set_text(device, "DEVICE_PORT", "PORT", pty)
        .await
        .expect("set the port");
    tokio::time::sleep(Duration::from_millis(300)).await;
}

async fn settle(focuser: &IndiFocuser) {
    for _ in 0..300 {
        if !FocuserDriver::is_moving(focuser).await.expect("motion") {
            return;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    panic!("the focuser never stopped");
}

/// The driver reports the stop before its next position read (it reads the
/// position once a second), so the position it published with the stop can
/// be up to a second old. Waits for the position to come up to `target`.
async fn arrive(focuser: &IndiFocuser, target: i32) -> i32 {
    settle(focuser).await;
    let stopped_at = FocuserDriver::get_position(focuser)
        .await
        .expect("position");
    for _ in 0..30 {
        if FocuserDriver::get_position(focuser)
            .await
            .expect("position")
            == target
        {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    stopped_at
}

#[tokio::test]
#[ignore = "needs the Gemini fakes and an indiserver; see the module header"]
async fn focuser() {
    let client = server().await;
    point_at(&client, FOCUSER, &ptys()["focuser"]).await;
    let mut focuser = IndiFocuser::new(client.clone(), FOCUSER);
    DeviceDriver::connect(&mut focuser)
        .await
        .expect("the focuser connects");
    wait_for("the focuser's position", 10, || {
        let client = client.clone();
        async move {
            client
                .read()
                .await
                .has_property(FOCUSER, "ABS_FOCUS_POSITION")
                .await
        }
    })
    .await;

    assert!(focuser.is_absolute().await.expect("absolute"));
    assert!(focuser.can_halt().await);
    let start = FocuserDriver::get_position(&focuser)
        .await
        .expect("position");
    println!(
        "focuser: position {start}, max {}, temperature {:?}",
        focuser.get_max_position().await,
        FocuserDriver::get_temperature(&focuser).await
    );
    assert_eq!(start, 5000);
    assert_eq!(focuser.get_max_position().await, 60000);
    assert_eq!(
        FocuserDriver::get_temperature(&focuser)
            .await
            .expect("temperature"),
        Some(12.5)
    );

    FocuserDriver::move_to(&mut focuser, 7000)
        .await
        .expect("move to 7000");
    assert!(FocuserDriver::is_moving(&focuser).await.expect("motion"));
    let stopped_at = arrive(&focuser, 7000).await;
    let moved = FocuserDriver::get_position(&focuser)
        .await
        .expect("position");
    println!("focuser: move_to(7000) read {stopped_at} as it stopped, then {moved}");
    assert_eq!(moved, 7000);

    FocuserDriver::move_relative(&mut focuser, -1500)
        .await
        .expect("move in 1500");
    arrive(&focuser, 5500).await;
    assert_eq!(
        FocuserDriver::get_position(&focuser)
            .await
            .expect("position"),
        5500
    );

    assert_eq!(focuser.get_backlash().await, Some(0));
    focuser.set_backlash(40).await.expect("set the backlash");
    focuser.set_backlash_enabled(true).await.expect("enable it");
    wait_for("the driver to report the backlash", 10, || async {
        focuser.get_backlash().await == Some(40)
            && focuser.is_backlash_enabled().await == Some(true)
    })
    .await;
    focuser
        .set_backlash_enabled(false)
        .await
        .expect("disable it");
    println!("focuser: backlash set to 40 and enabled, then disabled");

    // Halt: start a long move and stop it part way.
    let mover = {
        let client = client.clone();
        tokio::spawn(async move {
            let mut focuser = IndiFocuser::new(client, FOCUSER);
            FocuserDriver::move_to(&mut focuser, 55000).await
        })
    };
    let after_move = mover.await.expect("the move task");
    tokio::time::sleep(Duration::from_millis(1500)).await;
    FocuserDriver::halt(&mut focuser).await.expect("halt");
    settle(&focuser).await;
    let stopped_at = FocuserDriver::get_position(&focuser)
        .await
        .expect("position");
    println!("focuser: move_to(55000) -> {after_move:?}, halted at {stopped_at}");
    assert!(stopped_at < 55000, "the halt stopped the move");
    assert!(!FocuserDriver::is_moving(&focuser).await.expect("motion"));

    DeviceDriver::disconnect(&mut focuser)
        .await
        .expect("the focuser disconnects");
}

#[tokio::test]
#[ignore = "needs the Gemini fakes and an indiserver; see the module header"]
async fn flat_panel() {
    let client = server().await;
    point_at(&client, PANEL, &ptys()["panel"]).await;
    let panel = IndiCoverCalibrator::new(client.clone(), PANEL);
    panel.connect().await.expect("the panel connects");
    wait_for("the panel's light", 15, || {
        let client = client.clone();
        async move {
            client
                .read()
                .await
                .has_property(PANEL, "FLAT_LIGHT_CONTROL")
                .await
        }
    })
    .await;

    let first = CoverCalibratorDriver::status(&panel).await.expect("status");
    wait_for("the panel's first status poll", 5, || async {
        CoverCalibratorDriver::cover_status(&panel)
            .await
            .expect("cover")
            != CoverStatus::Unknown
    })
    .await;
    let state = CoverCalibratorDriver::status(&panel).await.expect("status");
    println!("panel: connected, first read {first:?}, then {state:?}");
    assert_eq!(state.cover, CoverStatus::Closed);
    assert_eq!(state.calibrator, CalibratorStatus::Off);

    CoverCalibratorDriver::calibrator_on(&panel, 128)
        .await
        .expect("light on at 128");
    wait_for("the light to come on", 5, || async {
        CoverCalibratorDriver::calibrator_status(&panel)
            .await
            .expect("calibrator")
            == CalibratorStatus::Ready
    })
    .await;
    let lit = CoverCalibratorDriver::status(&panel).await.expect("status");
    println!("panel: after calibrator_on(128) {lit:?}");
    assert_eq!(lit.calibrator, CalibratorStatus::Ready);
    assert_eq!(lit.brightness, 128);

    CoverCalibratorDriver::calibrator_off(&panel)
        .await
        .expect("light off");
    wait_for("the light to go off", 5, || async {
        CoverCalibratorDriver::calibrator_status(&panel)
            .await
            .expect("calibrator")
            == CalibratorStatus::Off
    })
    .await;

    for (open, arrived) in [(true, CoverStatus::Open), (false, CoverStatus::Closed)] {
        if open {
            CoverCalibratorDriver::open_cover(&panel)
                .await
                .expect("open the cover");
        } else {
            CoverCalibratorDriver::close_cover(&panel)
                .await
                .expect("close the cover");
        }
        let first = CoverCalibratorDriver::cover_status(&panel)
            .await
            .expect("cover status");
        wait_for("the cover to arrive", 10, || async {
            CoverCalibratorDriver::cover_status(&panel)
                .await
                .expect("cover")
                == arrived
        })
        .await;
        println!("panel: cover {first:?} right after the command, then {arrived:?}");
    }

    panel.disconnect().await.expect("the panel disconnects");
}

#[tokio::test]
#[ignore = "needs the Gemini fakes and an indiserver; see the module header"]
async fn power_hub() {
    let client = server().await;
    point_at(&client, HUB, &ptys()["hub"]).await;
    let hub = IndiSwitchDevice::new(client.clone(), HUB);
    hub.connect().await.expect("the hub connects");
    wait_for("the hub's outputs", 15, || {
        let client = client.clone();
        async move { client.read().await.has_property(HUB, "USB_PORTS").await }
    })
    .await;
    tokio::time::sleep(Duration::from_secs(1)).await;

    let count = hub.count().await.expect("count");
    println!("hub: {count} switches");
    for index in 0..count {
        println!(
            "  [{index}] {:?} | {:?} | write {:?} | state {:?} | value {:?} in {:?}..{:?} step {:?}",
            hub.switch_name(index).await,
            hub.switch_description(index).await,
            hub.can_write(index).await,
            hub.state(index).await,
            hub.value(index).await,
            hub.min_value(index).await,
            hub.max_value(index).await,
            hub.step(index).await,
        );
    }

    let at = |wanted: &'static str| {
        let hub = &hub;
        async move {
            for index in 0..hub.count().await.expect("count") {
                if hub.switch_name(index).await.expect("name") == wanted {
                    return index;
                }
            }
            panic!("the hub has no {wanted}");
        }
    };
    let usb_c = at("USB C").await;
    let dew_6 = at("DEW 6").await;
    let dew_6_output = at("Current Output: DEW 6 Current Output (%)").await;
    let voltage = at("Sensors: Voltage (V)").await;
    assert!((hub.value(voltage).await.expect("voltage") - 12.4).abs() < 1e-9);

    hub.set_state(usb_c, true).await.expect("USB C on");
    hub.set_value(dew_6, 40.0).await.expect("DEW 6 at 40 %");
    hub.set_state(dew_6, true).await.expect("DEW 6 on");
    wait_for("the hub to report the new outputs", 20, || async {
        hub.state(usb_c).await.expect("USB C")
            && hub.state(dew_6).await.expect("DEW 6")
            && hub.value(dew_6_output).await.expect("DEW 6 output") == 40.0
    })
    .await;
    println!(
        "hub: USB C on, DEW 6 at {:?} with output {:?}",
        hub.value(dew_6).await,
        hub.value(dew_6_output).await
    );
    hub.set_state(usb_c, false).await.expect("USB C off");
    wait_for("USB C to go off", 20, || async {
        !hub.state(usb_c).await.expect("USB C")
    })
    .await;

    hub.disconnect().await.expect("the hub disconnects");
}
