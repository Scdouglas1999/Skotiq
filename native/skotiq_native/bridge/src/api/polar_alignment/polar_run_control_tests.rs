use crate::api::polar_alignment::run_control::{try_admit_polar_run, POLAR_RUN};
use skotiq_sequencer::{
    rotate_for_next_point, slew_to_pole_region, PolarAlignReport, PolarAlignStatus,
    PolarAlignmentImageData, SlewOutcome, POLE_REGION_MERIDIAN_MARGIN_HOURS,
};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

/// One polar alignment at a time: admitting a run clears its cancel, and a
/// second start is refused while the first holds its admission.
#[tokio::test]
async fn one_admission_at_a_time_and_release_on_drop() {
    // Admission reads the process executor's state, which the run tests drive.
    let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
    let _globals = polar_globals_test_lock().lock().await;
    let cancel = POLAR_RUN.cancel().token();
    cancel.store(true, Ordering::Relaxed);

    let first = try_admit_polar_run().await.expect("first run admitted");
    assert!(POLAR_RUN.is_running());
    assert!(!cancel.load(Ordering::Relaxed));

    assert!(try_admit_polar_run().await.is_err());

    drop(first);
    assert!(!POLAR_RUN.is_running());
    let second = try_admit_polar_run()
        .await
        .expect("second run admitted after release");
    drop(second);
    assert!(!POLAR_RUN.is_running());
}

struct Silent;

impl PolarAlignReport for Silent {
    fn status(&self, _status: PolarAlignStatus) {}
    fn image(&self, _image: PolarAlignmentImageData) {}
}

/// A context on the app's device layer, as a screen run gets one.
fn device_context(mount_id: &str) -> skotiq_sequencer::InstructionContext {
    let mut run = skotiq_sequencer::instructions::RunShared::new(
        crate::unified_device_ops::create_unified_device_ops(),
    );
    run.rig.mount_id = Some(mount_id.to_string());
    skotiq_sequencer::InstructionContext::new(run, Arc::new(AtomicBool::new(false)))
}

/// Serializes the tests that touch the polar run's cancel flag.
fn polar_globals_test_lock() -> &'static tokio::sync::Mutex<()> {
    static LOCK: std::sync::OnceLock<tokio::sync::Mutex<()>> = std::sync::OnceLock::new();
    LOCK.get_or_init(|| tokio::sync::Mutex::new(()))
}

/// A rotation step on an of-date mount turns the RA axis and leaves the
/// declination axis where it was.
#[tokio::test]
async fn a_rotation_step_leaves_an_of_date_mounts_declination_alone() {
    use crate::device::{DeviceInfo, DeviceKind, DriverType};
    use crate::device_manager::get_device_manager;
    use crate::simulator::config::{SimFrameGuard, SimMountFrame};
    use crate::simulator::mount::get_sim_mount;
    use crate::simulator::sim_singleton_test_lock;

    let _serialized = sim_singleton_test_lock().lock().await;
    let _globals = polar_globals_test_lock().lock().await;
    let _frame = SimFrameGuard::pin(SimMountFrame::OfDate);
    let mount_id = "sim_mount_polar_rotation";
    crate::simulator::register_connected(
        get_device_manager(),
        DeviceInfo {
            id: mount_id.to_string(),
            name: "Simulated Mount".to_string(),
            device_type: DeviceKind::Mount,
            driver_type: DriverType::Simulator,
            description: "Simulated mount".to_string(),
            driver_version: "1.0".to_string(),
            serial_number: None,
            unique_id: None,
            display_name: "Simulated Mount".to_string(),
        },
    )
    .await;
    crate::simulator::mount::cancel_sim_slew().await;

    // Three hours west of the meridian at Dec 60 of date, like run 1.
    let longitude = -75.3576;
    let lst = {
        use skotiq_astro_math::{julian_day, local_sidereal_time};
        local_sidereal_time(julian_day(&chrono::Utc::now()), longitude)
    };
    let start_ra = (lst - 3.0).rem_euclid(24.0);
    let start_dec = 60.1105;
    {
        let mut mount = get_sim_mount().write().await;
        mount.status.connected = true;
        mount.status.parked = false;
        mount.status.tracking = true;
        mount.status.slewing = false;
        mount.status.right_ascension = start_ra;
        mount.status.declination = start_dec;
        mount.status.sidereal_time = Some(lst);
    }

    let ctx = device_context(mount_id);
    for (point, expected_ra) in [(2, start_ra - 20.0 / 15.0), (3, start_ra - 40.0 / 15.0)] {
        let outcome = rotate_for_next_point(
            &ctx,
            &Silent,
            mount_id,
            point,
            20.0,
            false,
            longitude,
            Some(start_dec),
        )
        .await
        .expect("rotation step");
        assert!(matches!(outcome, SlewOutcome::Settled));
        let status = get_device_manager()
            .mount_get_status(mount_id)
            .await
            .unwrap();
        let dec_moved_arcsec = (status.declination - start_dec) * 3600.0;
        let ra_error_arcsec =
            ((status.right_ascension - expected_ra.rem_euclid(24.0)) * 15.0 * 3600.0)
                * start_dec.to_radians().cos();
        assert!(
            dec_moved_arcsec.abs() < 1.0,
            "point {point}: the declination axis moved {dec_moved_arcsec:.0}\""
        );
        assert!(
            ra_error_arcsec.abs() < 1.0,
            "point {point}: RA landed {ra_error_arcsec:.0}\" off the step"
        );
    }
}

/// The pole-region slew lands beside the meridian of date at Dec 60 of date.
///
/// Its target is the local sidereal time, an hour angle of zero of date, and
/// sending it down the J2000 slew path unconverted landed it off the meridian
/// and off Dec 60 by the precession.
#[tokio::test]
async fn the_pole_region_slew_lands_on_the_meridian_of_date() {
    use crate::device::{DeviceInfo, DeviceKind, DriverType};
    use crate::device_manager::get_device_manager;
    use crate::simulator::config::{SimFrameGuard, SimMountFrame};
    use crate::simulator::mount::get_sim_mount;
    use crate::simulator::sim_singleton_test_lock;
    use skotiq_astro_math::{julian_day, local_sidereal_time};

    let _serialized = sim_singleton_test_lock().lock().await;
    let _globals = polar_globals_test_lock().lock().await;
    let _frame = SimFrameGuard::pin(SimMountFrame::OfDate);
    let mount_id = "sim_mount_polar_pole_region";
    crate::simulator::register_connected(
        get_device_manager(),
        DeviceInfo {
            id: mount_id.to_string(),
            name: "Simulated Mount".to_string(),
            device_type: DeviceKind::Mount,
            driver_type: DriverType::Simulator,
            description: "Simulated mount".to_string(),
            driver_version: "1.0".to_string(),
            serial_number: None,
            unique_id: None,
            display_name: "Simulated Mount".to_string(),
        },
    )
    .await;
    crate::simulator::mount::cancel_sim_slew().await;
    {
        let mut mount = get_sim_mount().write().await;
        mount.status.connected = true;
        mount.status.parked = false;
        mount.status.tracking = true;
        mount.status.slewing = false;
    }

    let longitude = -75.3576;
    let ctx = device_context(mount_id);
    let lst = local_sidereal_time(julian_day(&chrono::Utc::now()), longitude);
    let outcome = slew_to_pole_region(&ctx, &Silent, mount_id, true, true, longitude)
        .await
        .expect("pole-region slew");
    assert!(matches!(outcome, SlewOutcome::Settled));

    let status = get_device_manager()
        .mount_get_status(mount_id)
        .await
        .unwrap();
    let dec_off_arcsec = (status.declination - 60.0) * 3600.0;
    // A run rotating east starts just east of the meridian.
    let mut ra_off_hours =
        (status.right_ascension - (lst + POLE_REGION_MERIDIAN_MARGIN_HOURS)).rem_euclid(24.0);
    if ra_off_hours > 12.0 {
        ra_off_hours -= 24.0;
    }
    assert!(
        dec_off_arcsec.abs() < 1.0,
        "landed {dec_off_arcsec:.0}\" off Dec 60 of date"
    );
    // The target is the sidereal time when it was computed; a second of
    // clock between that and this test's reading is 15".
    assert!(
        (ra_off_hours * 15.0 * 3600.0).abs() < 60.0,
        "landed {:.0}\" of RA off its hour angle of date",
        ra_off_hours * 15.0 * 3600.0
    );
}
