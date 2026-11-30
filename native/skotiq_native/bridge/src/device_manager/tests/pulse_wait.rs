//! A guide pulse through the mount handle returns when the pulse is over, on
//! every protocol: the built-in guider's next pulse never overlaps this one.

use crate::device_manager::rig::mount::driver::DriverMount;
use crate::device_manager::rig::mount::Mount;
use skotiq_device::{DriverError, GuideDirection};
use std::sync::{Arc, Mutex as StdMutex};
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::time::Instant;

type Sent = Arc<StdMutex<Vec<Instant>>>;

/// A serial mount whose driver returns as soon as the pulse is sent, as the
/// OnStep timed pulse and iOptron do.
struct SendOnlyMount {
    sent: Sent,
    /// How long a coordinate read takes.
    read_time: Duration,
}

impl std::fmt::Debug for SendOnlyMount {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("SendOnlyMount")
    }
}

#[async_trait::async_trait]
impl skotiq_device::DeviceDriver for SendOnlyMount {
    fn id(&self) -> &str {
        "native:send_only:mount"
    }
    fn name(&self) -> &str {
        "Send-only Mount"
    }
    fn vendor(&self) -> skotiq_device::Vendor {
        skotiq_device::Vendor::OnStep
    }
    fn serial_number(&self) -> Option<String> {
        None
    }
    fn is_connected(&self) -> bool {
        true
    }
    async fn connect(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn disconnect(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
}

#[async_trait::async_trait]
impl skotiq_device::MountDriver for SendOnlyMount {
    async fn slew_to_coordinates(&mut self, _ra: f64, _dec: f64) -> Result<(), DriverError> {
        Ok(())
    }
    async fn get_coordinates(&self) -> Result<(f64, f64), DriverError> {
        tokio::time::sleep(self.read_time).await;
        Ok((0.0, 0.0))
    }
    async fn sync_to_coordinates(&mut self, _ra: f64, _dec: f64) -> Result<(), DriverError> {
        Ok(())
    }
    async fn park(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn unpark(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn is_slewing(&self) -> Result<bool, DriverError> {
        Ok(false)
    }
    async fn is_parked(&self) -> Result<bool, DriverError> {
        Ok(false)
    }
    async fn pulse_guide(
        &mut self,
        _direction: GuideDirection,
        _duration_ms: u32,
    ) -> Result<(), DriverError> {
        self.sent.lock().expect("lock sent").push(Instant::now());
        Ok(())
    }
    async fn abort_slew(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn set_tracking(&mut self, _enabled: bool) -> Result<(), DriverError> {
        Ok(())
    }
    async fn get_tracking(&self) -> Result<bool, DriverError> {
        Ok(true)
    }
    async fn set_tracking_rate(
        &mut self,
        _rate: skotiq_device::TrackingRate,
    ) -> Result<(), DriverError> {
        Ok(())
    }
    async fn get_tracking_rate(&self) -> Result<skotiq_device::TrackingRate, DriverError> {
        Ok(skotiq_device::TrackingRate::Sidereal)
    }
    async fn can_slew(&self) -> bool {
        true
    }
    async fn can_sync(&self) -> bool {
        true
    }
    async fn can_pulse_guide(&self) -> bool {
        true
    }
    async fn get_side_of_pier(&self) -> Result<skotiq_device::PierSide, DriverError> {
        Ok(skotiq_device::PierSide::East)
    }
    async fn get_alt_az(&self) -> Result<(f64, f64), DriverError> {
        Ok((45.0, 180.0))
    }
    async fn get_sidereal_time(&self) -> Result<f64, DriverError> {
        Ok(5.0)
    }
}

fn send_only_mount() -> (DriverMount, Sent) {
    slow_reading_mount(Duration::ZERO)
}

fn slow_reading_mount(read_time: Duration) -> (DriverMount, Sent) {
    let sent: Sent = Default::default();
    let mount = DriverMount::vendor(
        "native:send_only:mount",
        Box::new(SendOnlyMount {
            sent: Arc::clone(&sent),
            read_time,
        }),
    );
    (mount, sent)
}

fn gaps(sent: &Sent) -> Vec<Duration> {
    let sent = sent.lock().expect("lock sent");
    sent.windows(2).map(|pair| pair[1] - pair[0]).collect()
}

/// Calibration sends pulse after pulse in one direction: each starts after
/// the one before it has ended.
#[tokio::test]
async fn a_serial_mount_that_returns_at_once_is_waited_out() {
    let (mount, sent) = send_only_mount();
    let started = Instant::now();
    mount
        .pulse_guide(GuideDirection::West, 250)
        .await
        .expect("first pulse");
    assert!(started.elapsed() >= Duration::from_millis(250));
    mount
        .pulse_guide(GuideDirection::West, 250)
        .await
        .expect("second pulse");
    let gaps = gaps(&sent);
    assert_eq!(gaps.len(), 1);
    assert!(gaps[0] >= Duration::from_millis(250), "{gaps:?}");
}

/// A pulse that waited for a read of the same serial mount still runs its
/// whole length before the next one: the wait for the port is not the pulse.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_pulse_queued_behind_a_read_is_still_waited_out() {
    let (mount, sent) = slow_reading_mount(Duration::from_millis(400));
    let mount = Arc::new(mount);
    let read = tokio::spawn({
        let mount = Arc::clone(&mount);
        async move { mount.coordinates().await }
    });
    tokio::time::sleep(Duration::from_millis(50)).await;
    for _ in 0..2 {
        mount
            .pulse_guide(GuideDirection::South, 100)
            .await
            .expect("pulse");
    }
    read.await.expect("join").expect("read");
    let gaps = gaps(&sent);
    assert_eq!(gaps.len(), 1);
    assert!(gaps[0] >= Duration::from_millis(100), "{gaps:?}");
}

/// Stopping the mount ends the wait for a pulse: an abort does not sit out
/// the rest of a long pulse.
#[tokio::test]
async fn an_abort_ends_the_wait_for_a_pulse() {
    let (mount, _sent) = send_only_mount();
    let mount = Arc::new(mount);
    let started = Instant::now();
    let pulse = tokio::spawn({
        let mount = Arc::clone(&mount);
        async move { mount.pulse_guide(GuideDirection::North, 10_000).await }
    });
    tokio::time::sleep(Duration::from_millis(100)).await;
    mount.abort().await.expect("abort");
    pulse.await.expect("join").expect("pulse");
    assert!(
        started.elapsed() < Duration::from_secs(1),
        "{:?}",
        started.elapsed()
    );
}

const INDI_MOUNT: &str = "Fake Telescope";

/// A loopback INDI server whose telescope has the timed-guide properties and
/// records when each guide pulse arrives. Like most INDI drivers it answers
/// the write at once and runs the pulse on its own timer.
async fn indi_server() -> (
    skotiq_indi::IndiClient,
    Arc<StdMutex<Vec<std::time::Instant>>>,
) {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let port = listener.local_addr().expect("address").port();
    let arrived: Arc<StdMutex<Vec<std::time::Instant>>> = Default::default();
    let record = Arc::clone(&arrived);
    tokio::spawn(async move {
        let (socket, _) = listener.accept().await.expect("accept");
        let (mut reader, mut writer) = socket.into_split();
        // Read as bytes, not lines: the client writes a command and its
        // newline separately, and the newline can be held back by Nagle.
        let mut chunk = [0u8; 4096];
        while let Ok(read) = reader.read(&mut chunk).await {
            if read == 0 {
                break;
            }
            let text = String::from_utf8_lossy(&chunk[..read]);
            if text.contains("<getProperties") {
                let mut definitions = format!(
                    "<defSwitchVector device=\"{INDI_MOUNT}\" name=\"CONNECTION\" state=\"Ok\" \
                     perm=\"rw\" rule=\"OneOfMany\">\
                     <defSwitch name=\"CONNECT\">On</defSwitch>\
                     <defSwitch name=\"DISCONNECT\">Off</defSwitch></defSwitchVector>\n"
                );
                for (property, first, second) in [
                    ("TELESCOPE_TIMED_GUIDE_NS", "TIMED_GUIDE_N", "TIMED_GUIDE_S"),
                    ("TELESCOPE_TIMED_GUIDE_WE", "TIMED_GUIDE_W", "TIMED_GUIDE_E"),
                ] {
                    definitions.push_str(&format!(
                        "<defNumberVector device=\"{INDI_MOUNT}\" name=\"{property}\" \
                         state=\"Idle\" perm=\"rw\">\
                         <defNumber name=\"{first}\" format=\"%.f\" min=\"0\" max=\"60000\" \
                         step=\"1\">0</defNumber>\
                         <defNumber name=\"{second}\" format=\"%.f\" min=\"0\" max=\"60000\" \
                         step=\"1\">0</defNumber></defNumberVector>\n"
                    ));
                }
                let _ = writer.write_all(definitions.as_bytes()).await;
            }
            if text.contains("<newNumberVector") && text.contains("TELESCOPE_TIMED_GUIDE_") {
                record
                    .lock()
                    .expect("lock arrivals")
                    .push(std::time::Instant::now());
            }
        }
    });
    let mut client = skotiq_indi::IndiClient::new("127.0.0.1", Some(port));
    client.connect().await.expect("connect");
    let deadline = Instant::now() + Duration::from_secs(5);
    while !client
        .has_property(INDI_MOUNT, "TELESCOPE_TIMED_GUIDE_WE")
        .await
    {
        assert!(Instant::now() < deadline, "definitions arrived");
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    (client, arrived)
}

/// An INDI telescope's pulse is a property write the server answers at once;
/// the next pulse still goes out only after this one's length.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn an_indi_pulse_is_waited_out() {
    let (client, arrived) = indi_server().await;
    let mount = DriverMount::indi(
        "indi:127.0.0.1:0:Fake Telescope",
        Arc::new(tokio::sync::RwLock::new(client)),
        INDI_MOUNT,
    );
    for _ in 0..2 {
        mount
            .pulse_guide(GuideDirection::East, 400)
            .await
            .expect("pulse");
    }
    let deadline = Instant::now() + Duration::from_secs(5);
    while arrived.lock().expect("lock arrivals").len() < 2 {
        assert!(Instant::now() < deadline, "both pulses arrived");
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    let arrived = arrived.lock().expect("lock arrivals");
    let gap = arrived[1] - arrived[0];
    assert!(gap >= Duration::from_millis(300), "{gap:?}");
}

/// A pulse of no length moves nothing, so nothing is sent: some protocols
/// would read 0 ms as a pulse of their shortest length or as "keep moving".
#[tokio::test]
async fn a_pulse_of_no_length_sends_nothing() {
    let manager = super::build_device_manager();
    let id = "native:send_only:mount";
    super::mount_home::register_mount(&manager, id, crate::device::DriverType::Native).await;
    let sent: Sent = Default::default();
    manager.hold_vendor_mount(
        id,
        Box::new(SendOnlyMount {
            sent: Arc::clone(&sent),
            read_time: Duration::ZERO,
        }),
    );
    manager
        .mount_pulse_guide(id, "north".to_string(), 0)
        .await
        .expect("a pulse of no length is done");
    assert!(sent.lock().expect("lock sent").is_empty());
}
