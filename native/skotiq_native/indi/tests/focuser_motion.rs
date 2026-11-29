//! A relative move on a real libindi focuser's properties
//! (`tests/drivers/myfocuserpro2.after.xml`, see `device_kind.rs`), replayed
//! by a scripted server that records what the client sends.

use skotiq_indi::{wait_for_definitions, IndiClient, IndiFocuser, IndiTimeoutConfig};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpListener;
use tokio::sync::RwLock;

const FOCUSER: &str = "MyFocuserPro2";

async fn focuser() -> (IndiFocuser, Arc<Mutex<Vec<String>>>) {
    let path =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/drivers/myfocuserpro2.after.xml");
    let definitions = std::fs::read_to_string(&path).expect("read the capture");
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let port = listener.local_addr().expect("address").port();
    let sent = Arc::new(Mutex::new(Vec::new()));
    let server_sent = sent.clone();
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
    let config = IndiTimeoutConfig {
        property_timeout_secs: 1,
        ..Default::default()
    };
    let mut client = IndiClient::with_timeout_config("127.0.0.1", Some(port), config);
    client.connect().await.expect("connect");
    let client = RwLock::new(client);
    wait_for_definitions(&client, Duration::from_secs(5)).await;
    (IndiFocuser::new(Arc::new(client), FOCUSER), sent)
}

#[tokio::test]
async fn a_relative_move_uses_the_directions_libindi_defines() {
    for (steps, direction) in [(100, "FOCUS_OUTWARD"), (-100, "FOCUS_INWARD")] {
        let (focuser, sent) = focuser().await;
        focuser
            .move_relative(steps)
            .await
            .unwrap_or_else(|e| panic!("move by {steps}: {e}"));
        let sent = sent.lock().unwrap().join("\n");
        assert!(
            sent.contains(&format!("<oneSwitch name=\"{direction}\">On</oneSwitch>")),
            "a move by {steps} sets {direction}: {sent}"
        );
    }
}

/// The myFocuserPro2 driver keeps backlash per direction, in
/// `BACKLASH_IN_*` and `BACKLASH_OUT_*`, not in libindi's `FOCUS_BACKLASH_*`.
/// Skotiq's one backlash value is both.
#[tokio::test]
async fn the_backlash_of_a_focuser_that_keeps_it_per_direction_reads_and_sets() {
    let (focuser, sent) = focuser().await;
    assert_eq!(focuser.get_backlash().await, Some(0));
    assert_eq!(focuser.is_backlash_enabled().await, Some(false));
    focuser.set_backlash(40).await.expect("set the backlash");
    focuser
        .set_backlash_enabled(true)
        .await
        .expect("enable the backlash");
    tokio::time::sleep(Duration::from_millis(200)).await;
    let sent = sent.lock().unwrap().join("\n");
    for property in ["BACKLASH_IN_VALUE", "BACKLASH_OUT_VALUE"] {
        assert!(
            sent.contains(&format!(
                "name=\"{property}\"><oneNumber name=\"Steps\">40</oneNumber>"
            )),
            "{property} got the steps: {sent}"
        );
    }
    for property in ["BACKLASH_IN_TOGGLE", "BACKLASH_OUT_TOGGLE"] {
        assert!(
            sent.contains(&format!(
                "name=\"{property}\"><oneSwitch name=\"INDI_ENABLED\">On"
            )),
            "{property} was enabled: {sent}"
        );
    }
}
