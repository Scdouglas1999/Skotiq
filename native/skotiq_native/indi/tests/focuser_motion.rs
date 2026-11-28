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
