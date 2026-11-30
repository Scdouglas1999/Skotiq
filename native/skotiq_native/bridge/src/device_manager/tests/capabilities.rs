//! A connected device's capabilities come from its handle, so what a device
//! says it supports is what its operations do.

use super::*;
use crate::device_capabilities::cache::invalidate_capability_cache_for_device;
use crate::device_capabilities::get_device_capabilities;
use crate::device_capabilities::types::DeviceCapabilities;
use crate::error::SkotiqError;

/// Registers and connects `id` on the app's device manager, the one the
/// capability API reads, with no capability cached for it.
async fn connect_sim(id: &str, device_type: DeviceKind) -> &'static DeviceManager {
    let manager = crate::device_manager::get_device_manager();
    manager
        .register_device(build_sim_info(id, device_type), false)
        .await;
    manager.connect_device(id).await.expect("connect simulator");
    invalidate_capability_cache_for_device(id).await;
    manager
}

async fn release(manager: &DeviceManager, id: &str) {
    manager
        .disconnect_device(id)
        .await
        .expect("disconnect simulator");
    manager.unregister_device(id).await;
}

#[tokio::test]
async fn a_simulated_focuser_reports_the_travel_it_moves_within() {
    let _guard = simulator_singleton_test_lock().lock().await;
    let id = "sim_focuser_41";
    let manager = connect_sim(id, DeviceKind::Focuser).await;

    let caps = get_device_capabilities(id).await;
    let travel = manager.focuser_get_details(id).await;
    release(manager, id).await;

    let DeviceCapabilities::Focuser(caps) = caps.expect("focuser capabilities") else {
        panic!("a focuser answers with focuser capabilities");
    };
    let (max_position, step_size) = travel.expect("focuser travel");
    assert_eq!(caps.max_position, max_position);
    assert_eq!(caps.step_size, Some(step_size));
}

#[tokio::test]
async fn a_simulated_switch_box_lists_the_channels_it_switches() {
    let _guard = simulator_singleton_test_lock().lock().await;
    let id = "sim_switch_41";
    let manager = connect_sim(id, DeviceKind::Switch).await;

    let caps = get_device_capabilities(id).await;
    let count = manager.switch_get_max(id).await.expect("switch count");
    let switch = manager.switch(id).await.expect("switch handle");
    let mut channels = Vec::new();
    for index in 0..count {
        channels.push((
            manager.switch_get_name(id, index).await.expect("name"),
            switch.can_write(index).await.expect("can write"),
            switch.min_value(index).await.expect("min"),
            switch.max_value(index).await.expect("max"),
        ));
    }
    drop(switch);
    release(manager, id).await;

    let DeviceCapabilities::Switch(caps) = caps.expect("switch capabilities") else {
        panic!("a switch answers with switch capabilities");
    };
    assert_eq!(caps.switch_count, count);
    let reported: Vec<_> = caps
        .switches
        .iter()
        .map(|s| (s.name.clone(), s.can_write, s.min_value, s.max_value))
        .collect();
    assert_eq!(reported, channels);
}

#[tokio::test]
async fn a_simulated_wheel_reports_the_slots_it_turns_between() {
    let _guard = simulator_singleton_test_lock().lock().await;
    let id = "sim_filterwheel_41";
    let manager = connect_sim(id, DeviceKind::FilterWheel).await;

    let caps = get_device_capabilities(id).await;
    let config = manager.filter_wheel_get_config(id).await;
    release(manager, id).await;

    let DeviceCapabilities::FilterWheel(caps) = caps.expect("wheel capabilities") else {
        panic!("a filter wheel answers with filter wheel capabilities");
    };
    let (count, _) = config.expect("wheel config");
    assert_eq!(caps.position_count, count);
}

/// A device that is registered but not connected has no driver to ask.
#[tokio::test]
async fn a_registered_accessory_that_is_not_connected_answers_not_connected() {
    let id = "sim_rotator_42";
    let manager = crate::device_manager::get_device_manager();
    manager
        .register_device(build_sim_info(id, DeviceKind::Rotator), false)
        .await;

    let answer = get_device_capabilities(id).await;
    manager.unregister_device(id).await;

    assert!(
        matches!(
            answer,
            Err(SkotiqError {
                kind: crate::error::ErrorKind::NotConnected,
                ..
            })
        ),
        "got {answer:?}"
    );
}

/// A camera or mount id nobody registered names no device to ask, the same
/// answer an accessory's gets.
#[tokio::test]
async fn an_unregistered_camera_or_mount_is_not_found() {
    for id in [
        "sim_camera_43",
        "sim_mount_43",
        "alpaca:http://127.0.0.1:9:camera:0",
    ] {
        let answer = get_device_capabilities(id).await;
        assert!(
            matches!(
                answer,
                Err(SkotiqError {
                    kind: crate::error::ErrorKind::DeviceNotFound,
                    ..
                })
            ),
            "{id}: got {answer:?}"
        );
    }
}

/// Every simulated accessory with a handle answers once connected, with the
/// capability set of its own type; a safety monitor has none to report.
#[tokio::test]
async fn every_connected_simulated_accessory_answers_through_its_handle() {
    let _guard = simulator_singleton_test_lock().lock().await;
    let cases = [
        ("sim_dome_44", DeviceKind::Dome),
        ("sim_rotator_44", DeviceKind::Rotator),
        ("sim_weather_44", DeviceKind::Weather),
        ("sim_cover_calibrator_44", DeviceKind::CoverCalibrator),
    ];
    for (id, device_type) in cases {
        let manager = connect_sim(id, device_type).await;
        let answer = get_device_capabilities(id).await;
        release(manager, id).await;
        let matches_type = matches!(
            (&answer, device_type),
            (Ok(DeviceCapabilities::Dome(_)), DeviceKind::Dome)
                | (Ok(DeviceCapabilities::Rotator(_)), DeviceKind::Rotator)
                | (Ok(DeviceCapabilities::Weather(_)), DeviceKind::Weather)
                | (
                    Ok(DeviceCapabilities::CoverCalibrator(_)),
                    DeviceKind::CoverCalibrator
                )
        );
        assert!(matches_type, "{id}: got {answer:?}");
    }
}

#[tokio::test]
async fn a_safety_monitor_has_no_capabilities_to_report() {
    let _guard = simulator_singleton_test_lock().lock().await;
    let id = "sim_safety_monitor_44";
    let manager = connect_sim(id, DeviceKind::SafetyMonitor).await;
    let answer = get_device_capabilities(id).await;
    release(manager, id).await;
    assert!(
        matches!(
            answer,
            Err(SkotiqError {
                kind: crate::error::ErrorKind::NotSupported,
                ..
            })
        ),
        "got {answer:?}"
    );
}

/// What a device supports is read again after it reconnects, whether the
/// user reconnects it or a reopen does: the device behind the id may have
/// changed.
#[tokio::test]
async fn a_reconnected_device_answers_with_freshly_read_capabilities() {
    let _guard = simulator_singleton_test_lock().lock().await;
    let id = "sim_focuser_42";
    let manager = connect_sim(id, DeviceKind::Focuser).await;
    let cached = || async {
        crate::device_capabilities::cache::capability_cache()
            .lock()
            .await
            .contains_key(id)
    };

    get_device_capabilities(id).await.expect("capabilities");
    assert!(cached().await);
    manager.reopen_device(id).await.expect("reopen");
    assert!(!cached().await, "a reopen kept the old capabilities");

    get_device_capabilities(id).await.expect("capabilities");
    manager.disconnect_device(id).await.expect("disconnect");
    manager.connect_device(id).await.expect("connect");
    assert!(!cached().await, "a reconnect kept the old capabilities");
    release(manager, id).await;
}
