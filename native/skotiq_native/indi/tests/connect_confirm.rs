//! How long a connect waits for the driver, against a scripted server whose
//! driver answers CONNECT the way libindi drivers do: nothing while the
//! handshake runs (the driver is single-threaded), then one CONNECTION update.

use skotiq_indi::IndiClient;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpListener;

const DEVICE: &str = "Slow Panel";

fn connection(state: &str, connected: bool) -> String {
    let (on, off) = if connected {
        ("On", "Off")
    } else {
        ("Off", "On")
    };
    format!(
        "<setSwitchVector device=\"{DEVICE}\" name=\"CONNECTION\" state=\"{state}\" timeout=\"60\">\
         <oneSwitch name=\"CONNECT\">{on}</oneSwitch>\
         <oneSwitch name=\"DISCONNECT\">{off}</oneSwitch>\
         </setSwitchVector>\n"
    )
}

/// A client on a server whose driver takes `handshake` to answer the first
/// CONNECT with CONNECTION in `state`, connected or not. Returns the client
/// and the count of CONNECT commands the server received.
async fn server(
    handshake: Duration,
    state: &'static str,
    connected: bool,
) -> (IndiClient, Arc<AtomicUsize>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let port = listener.local_addr().expect("address").port();
    let connects = Arc::new(AtomicUsize::new(0));
    let seen = connects.clone();
    tokio::spawn(async move {
        let (socket, _) = listener.accept().await.expect("accept");
        let (reader, writer) = socket.into_split();
        let writer = Arc::new(tokio::sync::Mutex::new(writer));
        let mut lines = BufReader::new(reader).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            if line.contains("<getProperties") {
                let def = format!(
                    "<defSwitchVector device=\"{DEVICE}\" name=\"CONNECTION\" label=\"Connection\" \
                     group=\"Main Control\" state=\"Idle\" perm=\"rw\" rule=\"OneOfMany\" timeout=\"60\">\
                     <defSwitch name=\"CONNECT\" label=\"Connect\">Off</defSwitch>\
                     <defSwitch name=\"DISCONNECT\" label=\"Disconnect\">On</defSwitch>\
                     </defSwitchVector>\n"
                );
                let _ = writer.lock().await.write_all(def.as_bytes()).await;
            }
            if line.contains("name=\"CONNECT\">On") && seen.fetch_add(1, Ordering::SeqCst) == 0 {
                let writer = writer.clone();
                tokio::spawn(async move {
                    tokio::time::sleep(handshake).await;
                    let _ = writer
                        .lock()
                        .await
                        .write_all(connection(state, connected).as_bytes())
                        .await;
                });
            }
        }
    });

    let mut client = IndiClient::new("127.0.0.1", Some(port));
    client
        .connect()
        .await
        .expect("connect to the scripted server");
    let deadline = Instant::now() + Duration::from_secs(5);
    while !client.has_property(DEVICE, "CONNECTION").await {
        assert!(Instant::now() < deadline, "the definitions never arrived");
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    (client, connects)
}

/// The Gemini flat panel driver tries the first-revision ping before the
/// current one and gives it 10 s, so a current panel answers CONNECT after
/// about 10 s.
#[tokio::test]
async fn a_driver_whose_handshake_takes_ten_seconds_connects() {
    let (mut client, _) = server(Duration::from_secs(10), "Ok", true).await;
    client
        .connect_and_confirm(DEVICE)
        .await
        .expect("the connect waits out the handshake");
    assert!(client.is_device_connected(DEVICE).await);
}

/// A driver that answers Alert with the device still disconnected has tried
/// and failed. Asking again only starts another handshake on the device.
#[tokio::test]
async fn a_refused_connect_ends_the_wait_without_asking_again() {
    let (mut client, connects) = server(Duration::from_millis(100), "Alert", false).await;
    let started = Instant::now();
    let result = client.connect_and_confirm(DEVICE).await;
    assert!(result.is_err(), "a refused connect is an error");
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "the refusal ended the wait, after {:?}",
        started.elapsed()
    );
    assert_eq!(connects.load(Ordering::SeqCst), 1, "CONNECT was sent once");
}
