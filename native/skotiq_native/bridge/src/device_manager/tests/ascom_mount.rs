//! What an ASCOM mount over COM answers where the recorded traces do not
//! look: the availability of a status, the capability report, and the
//! commands refused before the driver is reached.

use super::*;
use crate::ascom_wrapper::fake_com::{telescope, Answer, Call};
use crate::ascom_wrapper::mount::test_support::scripted_mount_wrapper;
use crate::device::{mount_status_field, DriverType, FieldAvailability};
use crate::device_capabilities::types::DeviceCapabilities;
use crate::device_manager::error::DeviceOpError;
use crate::device_manager::tests::mount_home::register_mount;
use skotiq_ascom::com::{ComValue, Dispatch};
use std::sync::Mutex as StdMutex;

const ID: &str = "ascom:Ops.Telescope";

type Seen = Arc<StdMutex<Vec<String>>>;

async fn mount_over(
    script: impl FnMut(&Call<'_>) -> Answer + Send + 'static,
) -> (Arc<DeviceManager>, Seen) {
    let manager = build_device_manager();
    register_mount(&manager, ID, DriverType::Ascom).await;
    let seen: Seen = Default::default();
    let log = Arc::clone(&seen);
    manager.hold_ascom_mount(
        ID,
        scripted_mount_wrapper(script, move |line| {
            log.lock().expect("lock seen").push(line)
        }),
    );
    (manager, seen)
}

fn sent(seen: &Seen, prefix: &str) -> bool {
    seen.lock()
        .expect("lock seen")
        .iter()
        .any(|line| line.starts_with(prefix))
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_status_whose_capability_probes_answered_marks_them_available() {
    let (manager, _) = mount_over(telescope(&[])).await;
    let status = manager.mount_get_status(ID).await.expect("status");
    assert_eq!(
        status.availability.get(mount_status_field::CAPABILITIES),
        Some(&FieldAvailability::Available)
    );
}

/// A busy driver that refuses `CanPark` has not said it cannot park: the
/// status says its capabilities are unknown.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_refused_capability_probe_leaves_the_status_capabilities_unknown() {
    let (manager, _) = mount_over(telescope(&["get:CanPark"])).await;
    let status = manager.mount_get_status(ID).await.expect("status");
    assert!(!status.can_park);
    assert!(
        matches!(
            status.availability.get(mount_status_field::CAPABILITIES),
            Some(FieldAvailability::Error(_))
        ),
        "{:?}",
        status.availability
    );
}

/// A driver without `CanPark` has answered: it cannot park.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_capability_probe_the_driver_lacks_is_an_answer() {
    let mut inner = telescope(&[]);
    let (manager, _) = mount_over(move |call| {
        if call.member == "CanPark" {
            return Err(crate::ascom_wrapper::fake_com::not_implemented("CanPark"));
        }
        inner(call)
    })
    .await;
    let status = manager.mount_get_status(ID).await.expect("status");
    assert!(!status.can_park);
    assert_eq!(
        status.availability.get(mount_status_field::CAPABILITIES),
        Some(&FieldAvailability::Available)
    );
}

/// `pierUnknown` is a mount that does not report its pier side, as over
/// Alpaca.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn an_unknown_pier_side_reads_as_not_reported() {
    let mut inner = telescope(&[]);
    let (manager, _) = mount_over(move |call| {
        if call.dispatch == Dispatch::Get && call.member == "SideOfPier" {
            return Ok(ComValue::I4(-1));
        }
        inner(call)
    })
    .await;
    let status = manager.mount_get_status(ID).await.expect("status");
    assert_eq!(status.side_of_pier, None);
    assert_eq!(
        status.availability.get(mount_status_field::SIDE_OF_PIER),
        Some(&FieldAvailability::Unsupported)
    );
}

/// A failed alt-az goto is reported in the driver's words and of its kind,
/// as every other mount command is.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_refused_alt_az_slew_keeps_the_drivers_words() {
    let (manager, _) = mount_over(telescope(&["SlewToAltAzAsync"])).await;
    let error = manager
        .mount_slew_alt_az(ID, 50.0, 120.0)
        .await
        .expect_err("a refused alt-az slew");
    assert_eq!(
        error.to_string(),
        "Failed to call method SlewToAltAzAsync: the mount is busy"
    );
}

/// `DriveRates` has no rate 4 and no rate 7: neither is sent to the driver.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_rate_drive_rates_lacks_is_not_sent() {
    let (manager, seen) = mount_over(telescope(&[])).await;
    let custom = manager
        .mount_set_tracking_rate(ID, 4)
        .await
        .expect_err("a custom rate");
    assert!(
        matches!(custom, DeviceOpError::Unsupported { .. }),
        "{custom:?}"
    );
    let unknown = manager
        .mount_set_tracking_rate(ID, 7)
        .await
        .expect_err("rate 7");
    assert!(
        matches!(unknown, DeviceOpError::InvalidParameter { .. }),
        "{unknown:?}"
    );
    assert!(!sent(&seen, "put TrackingRate"), "{seen:?}");
}

async fn mount_capabilities(
    manager: &DeviceManager,
) -> crate::device_capabilities::types::MountCapabilities {
    let mount = manager.mount(ID).await.expect("mount handle");
    match mount.capabilities(ID).await.expect("capabilities") {
        DeviceCapabilities::Mount(caps) => caps,
        other => panic!("a mount answered {other:?}"),
    }
}

/// `AbortSlew` is a mandatory member of every `ITelescope`: a COM mount
/// offers it, so the app's Stop is never refused as unsupported.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn an_ascom_mount_can_abort_a_slew() {
    let (manager, _) = mount_over(telescope(&[])).await;
    assert!(mount_capabilities(&manager).await.can_abort_slew);
}

/// The capability report carries whether the mount tracks, as every other
/// protocol's does.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_capabilities_say_whether_the_mount_tracks() {
    let (manager, _) = mount_over(telescope(&[])).await;
    let caps = mount_capabilities(&manager).await;
    assert_eq!(caps.tracking, Some(false));
    assert!(caps.can_move_axis);
    assert_eq!(caps.axis_count, 2);
    assert!(caps.is_equatorial);
}
