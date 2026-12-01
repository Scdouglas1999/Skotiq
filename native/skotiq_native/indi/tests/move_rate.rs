//! The move rates of an INDI mount, through `TELESCOPE_SLEW_RATE`.
//!
//! A scripted server replays the definitions INDI's telescope simulator
//! (2.2.5) sends once connected (`tests/drivers/telescope_simulator.after.xml`)
//! and answers every switch write the way the simulator does: with the
//! switches set as asked.

use skotiq_device::{MountDriver, MoveRate};
use skotiq_indi::{wait_for_definitions, IndiClient, IndiMount};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpListener;
use tokio::sync::RwLock;

const MOUNT: &str = "Telescope Simulator";

fn definitions() -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/drivers/telescope_simulator.after.xml");
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("read {}: {e}", path.display()))
}

/// A connected client and the switch writes the server received, in order.
async fn simulator() -> (Arc<RwLock<IndiClient>>, Arc<Mutex<Vec<String>>>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let port = listener.local_addr().expect("address").port();
    let writes = Arc::new(Mutex::new(Vec::new()));
    let seen = writes.clone();
    tokio::spawn(async move {
        let (socket, _) = listener.accept().await.expect("accept");
        let (reader, mut writer) = socket.into_split();
        let mut lines = BufReader::new(reader).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            if line.contains("<getProperties") {
                let _ = writer.write_all(definitions().as_bytes()).await;
            } else if line.contains("<newSwitchVector") {
                seen.lock().unwrap().push(line.clone());
                let answer = line
                    .replace("<newSwitchVector", "<setSwitchVector state=\"Ok\"")
                    .replace("</newSwitchVector>", "</setSwitchVector>");
                let _ = writer.write_all(format!("{answer}\n").as_bytes()).await;
            }
        }
    });
    let mut client = IndiClient::new("127.0.0.1", Some(port));
    client.connect().await.expect("connect");
    let client = Arc::new(RwLock::new(client));
    wait_for_definitions(&client, Duration::from_secs(5)).await;
    (client, writes)
}

/// The writes once one of them names `property` (the client sends on its
/// own task), or panics after five seconds.
async fn writes_once(writes: &Mutex<Vec<String>>, property: &str) -> Vec<String> {
    let started = std::time::Instant::now();
    loop {
        let seen = writes.lock().unwrap().clone();
        if seen
            .iter()
            .any(|w| w.contains(&format!("name=\"{property}\"")))
        {
            return seen;
        }
        assert!(
            started.elapsed() < Duration::from_secs(5),
            "no {property} write: {seen:?}"
        );
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

fn named(label: &str, index: u32) -> MoveRate {
    MoveRate {
        label: Some(label.to_string()),
        min_deg_s: None,
        max_deg_s: None,
        index: Some(index),
    }
}

/// The rates are the slew-rate switches, by their labels, in the driver's
/// order; INDI states no speed for them.
#[tokio::test]
async fn an_indi_mount_lists_its_slew_rate_switches() {
    let (client, _) = simulator().await;
    let mount = IndiMount::new(client, MOUNT);
    let description = mount.describe().await;
    assert!(description.can_move_axis);
    assert_eq!(
        description.move_rates,
        vec![
            named("Guide", 0),
            named("Centering", 1),
            named("Find", 2),
            named("Max", 3),
        ]
    );
}

/// Selecting a rate switches On exactly the element at that index (the
/// simulator's third switch is `3x`, its Find rate), before the move.
#[tokio::test]
async fn a_selected_rate_switches_its_own_element_before_the_move() {
    let (client, writes) = simulator().await;
    let mut mount = IndiMount::new(client, MOUNT);
    mount.select_move_rate(2).await.expect("select Find");
    mount.move_axis(0, 1.0).await.expect("move east");
    let writes = writes_once(&writes, "TELESCOPE_MOTION_WE").await;
    let slew_rate = writes
        .iter()
        .position(|w| w.contains("name=\"TELESCOPE_SLEW_RATE\""))
        .expect("a slew-rate write");
    assert!(
        writes[slew_rate].contains("<oneSwitch name=\"3x\">On</oneSwitch>"),
        "{}",
        writes[slew_rate]
    );
    assert!(!writes[slew_rate].contains("<oneSwitch name=\"4x\">On</oneSwitch>"));
    let motion = writes
        .iter()
        .position(|w| w.contains("name=\"TELESCOPE_MOTION_WE\""))
        .expect("a motion write");
    assert!(slew_rate < motion);
}

/// An index the driver does not list is refused, and nothing is written.
#[tokio::test]
async fn a_rate_the_driver_does_not_list_is_refused() {
    let (client, writes) = simulator().await;
    let mut mount = IndiMount::new(client, MOUNT);
    assert!(mount.select_move_rate(4).await.is_err());
    mount.move_axis(0, 0.0).await.expect("stop");
    let writes = writes_once(&writes, "TELESCOPE_MOTION_WE").await;
    assert!(!writes
        .iter()
        .any(|w| w.contains("name=\"TELESCOPE_SLEW_RATE\"")));
}
