use super::*;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpListener;

/// A loopback INDI server whose devices publish only `DRIVER_INFO` with the
/// given `DRIVER_INTERFACE` bits.
async fn server_with(devices: &'static [(&'static str, u32)]) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let port = listener.local_addr().expect("address").port();
    tokio::spawn(async move {
        let (socket, _) = listener.accept().await.expect("accept");
        let (reader, mut writer) = socket.into_split();
        let mut lines = BufReader::new(reader).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            if line.contains("<getProperties") {
                for (name, interface) in devices {
                    let definition = format!(
                        "<defTextVector device=\"{name}\" name=\"DRIVER_INFO\" state=\"Idle\" \
                         perm=\"ro\"><defText name=\"DRIVER_INTERFACE\">{interface}</defText>\
                         </defTextVector>\n"
                    );
                    let _ = writer.write_all(definition.as_bytes()).await;
                }
            }
        }
    });
    port
}

/// Skotiq guides through the built-in guider or PHD2: an INDI device that is
/// only a guide port (an ST4 box) has nothing to drive it, so it is not
/// listed. A camera that also guides is listed as the camera it is.
#[tokio::test]
async fn an_indi_guide_port_is_not_listed() {
    const CCD: u32 = 1 << 1;
    const GUIDER: u32 = 1 << 2;
    let port = server_with(&[("ST4 Box", GUIDER), ("Guide CCD", CCD | GUIDER)]).await;
    let manager = build_device_manager();

    let listed = manager
        .discover_indi_devices("127.0.0.1", port)
        .await
        .expect("the loopback server answers");

    let kinds: Vec<(&str, DeviceKind)> = listed
        .iter()
        .map(|d| (d.name.as_str(), d.device_type))
        .collect();
    assert_eq!(kinds, [("Guide CCD", DeviceKind::Camera)]);
}
