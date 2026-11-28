//! The switches Skotiq offers for an INDI power box, from what a real driver
//! publishes once connected (`tests/drivers/gemini_pbh.after.xml`, see
//! `device_kind.rs` for how it was recorded), replayed by a scripted server.

use skotiq_device::SwitchDriver;
use skotiq_indi::{wait_for_definitions, IndiClient, IndiSwitchDevice};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpListener;
use tokio::sync::RwLock;

const HUB: &str = "Gemini Power Box Hub Advanced v3";

fn fixture(name: &str) -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/drivers")
        .join(name);
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("read {}: {e}", path.display()))
}

async fn hub() -> IndiSwitchDevice {
    hub_recording().await.0
}

/// The hub and every line the client sent the server.
async fn hub_recording() -> (IndiSwitchDevice, Arc<std::sync::Mutex<Vec<String>>>) {
    hub_defined_by(fixture("gemini_pbh.after.xml")).await
}

/// A switch device on a server that answers `definitions`, and every line
/// the client sent.
async fn hub_defined_by(
    definitions: String,
) -> (IndiSwitchDevice, Arc<std::sync::Mutex<Vec<String>>>) {
    let sent = Arc::new(std::sync::Mutex::new(Vec::new()));
    let server_sent = sent.clone();
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let port = listener.local_addr().expect("address").port();
    tokio::spawn(async move {
        let (socket, _) = listener.accept().await.expect("accept");
        let (reader, mut writer) = socket.into_split();
        let mut lines = BufReader::new(reader).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            server_sent.lock().unwrap().push(line.clone());
            if line.contains("<getProperties") {
                let _ = writer.write_all(definitions.as_bytes()).await;
            }
        }
    });
    let mut client = IndiClient::new("127.0.0.1", Some(port));
    client.connect().await.expect("connect");
    let client = RwLock::new(client);
    wait_for_definitions(&client, Duration::from_secs(5)).await;
    (IndiSwitchDevice::new(Arc::new(client), HUB), sent)
}

/// `(description, name)` of every switch, in index order.
async fn listing(hub: &IndiSwitchDevice) -> Vec<(String, String)> {
    let mut out = Vec::new();
    for index in 0..hub.count().await.expect("count") {
        out.push((
            hub.switch_description(index).await.expect("description"),
            hub.switch_name(index).await.expect("name"),
        ));
    }
    out
}

#[tokio::test]
async fn the_connection_settings_of_the_driver_are_not_switches() {
    let hub = hub().await;
    for (description, name) in listing(&hub).await {
        for setting in ["CONNECTION_MODE", "DEVICE_BAUD_RATE", "DEVICE_AUTO_SEARCH"] {
            assert!(
                !description.starts_with(setting),
                "{setting} is offered as switch {name:?}"
            );
        }
    }
}

/// Switches are addressed by index, so every reading of the device must
/// number them the same way.
#[tokio::test]
async fn every_client_numbers_the_switches_the_same_way() {
    let first = listing(&hub().await).await;
    for _ in 0..4 {
        assert_eq!(listing(&hub().await).await, first);
    }
}

/// The outputs come first, under the names the driver gives them, then the
/// driver's other settings.
#[tokio::test]
async fn the_outputs_are_named_as_the_driver_names_them() {
    let names: Vec<String> = listing(&hub().await)
        .await
        .into_iter()
        .map(|(_, name)| name)
        .collect();
    assert_eq!(
        &names[..12],
        [
            "DC 2", "DC 3", "DC 4", "DC 5", "DEW 6", "DEW 7", "USB A", "USB B", "USB C", "USB D",
            "USB E", "USB F"
        ]
    );
    assert_eq!(
        &names[12..18],
        [
            "DEW 6 Mode: Auto",
            "DEW 6 Mode: Manual PWM",
            "DEW 6 Mode: Switch",
            "DEW 7 Mode: Auto",
            "DEW 7 Mode: Manual PWM",
            "DEW 7 Mode: Switch",
        ]
    );
}

#[tokio::test]
async fn a_dew_channel_is_set_by_its_duty_cycle() {
    let (hub, sent) = hub_recording().await;
    let dew = 4;
    assert_eq!(hub.switch_name(dew).await.expect("name"), "DEW 6");
    assert_eq!(hub.min_value(dew).await.expect("min"), 0.0);
    assert_eq!(hub.max_value(dew).await.expect("max"), 100.0);
    assert_eq!(hub.step(dew).await.expect("step"), 10.0);
    assert_eq!(hub.value(dew).await.expect("value"), 0.0);
    assert!(!hub.state(dew).await.expect("state"));

    hub.set_value(dew, 40.0).await.expect("set the duty cycle");
    hub.set_state(dew, true).await.expect("turn the channel on");
    tokio::time::sleep(Duration::from_millis(200)).await;
    let sent = sent.lock().unwrap().join("\n");
    assert!(
        sent.contains("name=\"DEW_DUTY_CYCLES\"") && sent.contains("name=\"DEW_CHANNEL_1\">40"),
        "the duty cycle went to DEW_DUTY_CYCLES: {sent}"
    );
    assert!(
        sent.contains("name=\"DEW_CHANNELS\""),
        "the toggle went to DEW_CHANNELS: {sent}"
    );
}

/// A plain output takes a value as on or off.
#[tokio::test]
async fn a_value_turns_a_plain_output_on() {
    let (hub, sent) = hub_recording().await;
    let usb_c = 8;
    assert_eq!(hub.switch_name(usb_c).await.expect("name"), "USB C");
    assert_eq!(hub.max_value(usb_c).await.expect("max"), 1.0);
    hub.set_value(usb_c, 1.0).await.expect("turn it on");
    tokio::time::sleep(Duration::from_millis(200)).await;
    let sent = sent.lock().unwrap().join("\n");
    assert!(
        sent.contains("name=\"USB_PORTS\"") && sent.contains("name=\"USB_PORT_3\">On"),
        "USB C went on through USB_PORTS: {sent}"
    );
}

/// The hub's readings are read-only switches whose value is the reading.
#[tokio::test]
async fn the_readings_are_read_only_switches() {
    let hub = hub().await;
    let listing = listing(&hub).await;
    let at = |wanted: &str| {
        i32::try_from(
            listing
                .iter()
                .position(|(_, name)| name == wanted)
                .unwrap_or_else(|| panic!("no {wanted:?} in {listing:?}")),
        )
        .expect("index")
    };
    for (name, reading) in [
        ("Sensors: Voltage (V)", 12.4),
        ("Sensors: Current (A)", 1.25),
        ("Environment: Humidity (%)", 71.0),
        ("Environment: Calculated Dew Point (C)", 3.2),
        ("Current Output: DEW 6 Current Output (%)", 0.0),
    ] {
        let index = at(name);
        let value = hub.value(index).await.expect("value");
        assert!((value - reading).abs() < 1e-9, "{name} reads {value}");
        assert!(!hub.can_write(index).await.expect("can write"), "{name}");
        assert!(
            hub.set_value(index, 1.0).await.is_err(),
            "{name} took a value"
        );
    }
    let voltage = at("Sensors: Voltage (V)");
    assert_eq!(hub.max_value(voltage).await.expect("max"), 999.0);
}

/// A number defined without its limits leaves the range to the caller's
/// defaults; the other switches still read.
#[tokio::test]
async fn a_reading_without_limits_reports_no_range() {
    let definitions = format!(
        "{}<defNumberVector device=\"{HUB}\" name=\"BARE\" label=\"Bare\" group=\"Main\" \
         state=\"Ok\" perm=\"ro\" timeout=\"0\">\
         <defNumber name=\"LEVEL\" label=\"Level\" format=\"%.1f\">4.5</defNumber>\
         </defNumberVector>\n",
        fixture("gemini_pbh.after.xml")
    );
    let (hub, _) = hub_defined_by(definitions).await;
    let names = listing(&hub).await;
    let bare = names
        .iter()
        .position(|(_, name)| name == "Bare: Level")
        .unwrap_or_else(|| panic!("no bare reading in {names:?}")) as i32;
    assert_eq!(hub.value(bare).await.expect("value"), 4.5);
    assert!(matches!(
        hub.min_value(bare).await,
        Err(skotiq_device::DriverError::NotSupported)
    ));
    assert_eq!(hub.max_value(4).await.expect("DEW 6 max"), 100.0);
}
