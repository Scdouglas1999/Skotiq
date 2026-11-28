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
    let definitions = fixture("gemini_pbh.after.xml");
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let port = listener.local_addr().expect("address").port();
    tokio::spawn(async move {
        let (socket, _) = listener.accept().await.expect("accept");
        let (reader, mut writer) = socket.into_split();
        let mut lines = BufReader::new(reader).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            if line.contains("<getProperties") {
                let _ = writer.write_all(definitions.as_bytes()).await;
            }
        }
    });
    let mut client = IndiClient::new("127.0.0.1", Some(port));
    client.connect().await.expect("connect");
    let client = RwLock::new(client);
    wait_for_definitions(&client, Duration::from_secs(5)).await;
    IndiSwitchDevice::new(Arc::new(client), HUB)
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
