//! The guard's findings answered by the run side, through the device
//! manager.

use crate::device_manager::motion_guard::{self as guard, Finding, MotionKind};

/// The live path through the device manager, idle: the simulated NYX runaway
/// is left alone while it climbs, caught and stopped once it dives toward the
/// horizon, slews are refused, the restart that follows marks the position
/// unknown, and the operator's confirmation clears it.
#[tokio::test]
async fn the_simulated_runaway_is_caught_and_recovered_end_to_end() {
    use crate::device::{DeviceInfo, DeviceKind, DriverType};
    use crate::device_manager::get_device_manager;
    use crate::simulator::mount::{get_sim_mount, SimulatedMount};
    use crate::simulator::sim_singleton_test_lock;
    use crate::simulator::{faults, runaway};

    let _serialized = sim_singleton_test_lock().lock().await;
    crate::mount_recovery::attach();
    guard::reset_for_tests();
    guard::set_config(guard::GuardConfig::default());
    faults::clear_all();
    runaway::reset();
    let device_id = "sim_mount_runaway_guard";
    crate::simulator::register_connected(
        get_device_manager(),
        DeviceInfo {
            id: device_id.to_string(),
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
        *mount = SimulatedMount::default();
        mount.status.connected = true;
        mount.status.parked = false;
        mount.status.tracking = true;
        // On the meridian, north of the zenith: the Dec run climbs to the
        // pole, then over it the tube falls toward the northern horizon.
        let jd = skotiq_astro_math::julian_day(&chrono::Utc::now());
        mount.status.right_ascension = skotiq_astro_math::local_sidereal_time(jd, 0.0);
        mount.status.declination = 80.0;
    }
    crate::state::get_state()
        .set_observer_location(Some(crate::storage::ObserverLocation {
            latitude: 40.0,
            longitude: 0.0,
            elevation: 0.0,
        }))
        .expect("test site");
    // Idle, so the position rules only start once the fault is recorded.
    faults::arm(
        "mount.runaway",
        faults::FaultSpec::new(
            faults::Trigger::Times(1),
            faults::Effect::Runaway {
                deg_per_sec: 4.7,
                run_secs: 14.0,
                blackout_secs: 1.5,
                delay_secs: 0.6,
            },
        ),
    );
    let mgr = get_device_manager();
    let mut caught = false;
    for _ in 0..60 {
        mgr.mount_get_status(device_id).await.ok();
        if guard::block_reason(device_id).is_some() {
            caught = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(400)).await;
    }
    assert!(caught, "the runaway was never flagged");
    let caught_at = guard::with_registry(|r| {
        r.mounts
            .get(device_id)
            .and_then(|e| e.detector.last())
            .and_then(|s| s.altitude_deg)
    })
    .expect("an altitude with a site set");
    assert!(
        caught_at < 25.0,
        "an idle mount moving above the horizon was treated as a fault at altitude {caught_at}"
    );
    let refused = mgr.mount_slew(device_id, 5.0, 20.0).await;
    assert!(
        refused.is_err(),
        "a slew was sent to a mount that is running away"
    );

    // Let the stop round run, the runaway finish, the blackout pass and the
    // mount come back at home.
    let mut lost_flagged = false;
    for _ in 0..40 {
        tokio::time::sleep(std::time::Duration::from_millis(400)).await;
        mgr.mount_get_status(device_id).await.ok();
        if guard::with_registry(|r| r.mounts.get(device_id).is_some_and(|e| e.lost.is_some())) {
            lost_flagged = true;
            break;
        }
    }
    let fault = guard::with_registry(|r| r.mounts.get(device_id).and_then(|e| e.fault.clone()))
        .expect("the fault is kept for the operator");
    assert!(
        fault.stop_attempts.iter().any(|a| a.contains("Abort slew")),
        "no stop was attempted: {:?}",
        fault.stop_attempts
    );
    assert!(
        lost_flagged,
        "the restart at home did not mark the position unknown"
    );
    assert!(
        crate::api::sequencer::lifecycle::api_sequencer_resume()
            .await
            .is_err(),
        "a run could be resumed while the mount's position is unknown"
    );

    crate::mount_recovery::confirm_rehomed(device_id).expect("the operator can confirm");
    assert!(guard::block_reason(device_id).is_none());
    faults::clear_all();
    runaway::reset();
    guard::reset_for_tests();
}

/// With no run active, motion Skotiq did not command and that is not heading
/// below the horizon is someone else's business: no fault, no alarm, no stop.
#[tokio::test]
async fn idle_motion_from_outside_skotiq_is_left_alone() {
    let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
    guard::reset_for_tests();
    guard::set_config(guard::GuardConfig::default());
    let device_id = "guard_idle_outside_motion";
    guard::with_registry(|r| {
        r.mounts.entry(device_id.to_string()).or_default();
    });
    crate::mount_recovery::handle_finding(
        device_id.to_string(),
        Finding::Motion {
            kind: MotionKind::Slewing,
            rate_deg_per_sec: 4.0,
        },
        false,
    )
    .await;
    let (fault, pending, stopping) = guard::with_registry(|r| {
        let e = r.mounts.get(device_id).unwrap();
        (e.fault.clone(), e.unrecorded_motion, e.stopping)
    });
    assert!(fault.is_none(), "an outside slew while idle became a fault");
    assert!(pending.is_some());
    assert!(!stopping);
    assert!(guard::block_reason(device_id).is_none());
    guard::reset_for_tests();
}
