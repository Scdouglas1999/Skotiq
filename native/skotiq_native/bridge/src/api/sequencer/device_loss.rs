//! The run's answer to a lost camera or mount. The run decides and acts
//! (checkpoint, pause, and lifting that pause when its devices are back);
//! the app passes on the device events it reads and tells the operator.

use crate::error::SkotiqError;

/// What the run did about a lost device.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RunDeviceLoss {
    /// Why the checkpoint written for the loss was not saved.
    pub checkpoint_error: Option<String>,
    /// Why the run could not be paused.
    pub pause_error: Option<String>,
}

/// A `device_type` device (the wire name: `"camera"`, `"mount"`, ...) was
/// lost. A run under way is checkpointed and, unless it is paused already
/// and no manual action holds it, paused with the origin
/// `"<device_type> disconnected"`.
pub async fn api_sequencer_device_lost(device_type: String) -> RunDeviceLoss {
    let outcome = skotiq_sequencer::get_executor()
        .read()
        .await
        .on_device_lost(&device_type)
        .await;
    RunDeviceLoss {
        checkpoint_error: outcome.checkpoint_error,
        pause_error: outcome.pause_error,
    }
}

/// A `device_type` device is connected again. When the run is paused for a
/// lost camera or mount and its camera and mount are all connected, the run
/// is resumed. Returns whether it was.
pub async fn api_sequencer_device_back(device_type: String) -> Result<bool, SkotiqError> {
    let waits_on = skotiq_sequencer::get_executor()
        .read()
        .await
        .device_loss_pause_waits_on(&device_type);
    let Some(device_ids) = waits_on else {
        return Ok(false);
    };
    let manager = crate::device_manager::get_device_manager();
    for device_id in &device_ids {
        if !manager.is_connected(device_id).await {
            return Ok(false);
        }
    }
    tracing::info!("The run's camera and mount are back; lifting the pause their loss placed");
    crate::sequence_run::resume().await?;
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use skotiq_sequencer::{AssignedDevices, ExecutorState, PauseCause};

    /// A two-minute wait started on the process executor with `devices` as
    /// its rig.
    async fn start_long_wait(devices: AssignedDevices) {
        skotiq_sequencer::get_executor()
            .write()
            .await
            .set_devices(devices);
        crate::sequence_run::tests::start_long_wait().await;
        reach(ExecutorState::Running).await;
    }

    async fn reach(state: ExecutorState) {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        while skotiq_sequencer::executor_handle().state() != state {
            assert!(
                std::time::Instant::now() < deadline,
                "run never reached {state:?}"
            );
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    }

    async fn stop() {
        crate::api::sequencer::lifecycle::api_sequencer_stop(None)
            .await
            .expect("run stops");
    }

    /// A lost camera pauses the run in the run's own words, and the run is
    /// resumed when the device is back and its camera and mount answer.
    #[tokio::test]
    async fn a_lost_camera_pauses_the_run_and_its_return_resumes_it() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        start_long_wait(AssignedDevices::default()).await;

        let lost = api_sequencer_device_lost("camera".to_string()).await;
        reach(ExecutorState::Paused).await;
        assert_eq!(lost.pause_error, None);
        assert_eq!(
            skotiq_sequencer::executor_handle().pause_cause(),
            Some(PauseCause::Requested("camera disconnected".to_string()))
        );

        assert_eq!(
            api_sequencer_device_back("focuser".to_string()).await,
            Ok(false)
        );
        assert_eq!(
            api_sequencer_device_back("camera".to_string()).await,
            Ok(true)
        );
        reach(ExecutorState::Running).await;
        stop().await;
    }

    /// The pause stays while the run's camera is not connected.
    #[tokio::test]
    async fn the_pause_stays_until_the_runs_camera_is_connected() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        start_long_wait(AssignedDevices {
            camera_id: Some("sim_camera_never_connected".to_string()),
            ..AssignedDevices::default()
        })
        .await;

        api_sequencer_device_lost("mount".to_string()).await;
        reach(ExecutorState::Paused).await;

        assert_eq!(
            api_sequencer_device_back("mount".to_string()).await,
            Ok(false)
        );
        assert_eq!(
            skotiq_sequencer::executor_handle().state(),
            ExecutorState::Paused
        );
        stop().await;
        skotiq_sequencer::get_executor()
            .write()
            .await
            .set_devices(AssignedDevices::default());
    }

    /// The run's camera, a simulator on the process device manager, drops and
    /// comes back: the run waits while the registry holds it lost and is
    /// resumed when the manager's own Connected for it is out.
    #[tokio::test]
    async fn the_runs_own_camera_back_in_the_registry_resumes_the_run() {
        use crate::device::{DeviceInfo, DeviceKind, DriverType};
        use crate::event::bus::EventPayload;
        use crate::event::equipment::EquipmentEvent;
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        let id = "sim_camera_device_loss";
        let manager = crate::device_manager::get_device_manager();
        manager
            .register_device(
                DeviceInfo {
                    id: id.to_string(),
                    name: "Simulated camera".to_string(),
                    device_type: DeviceKind::Camera,
                    driver_type: DriverType::Simulator,
                    description: "Simulator under test".to_string(),
                    driver_version: "1.0".to_string(),
                    serial_number: None,
                    unique_id: None,
                    display_name: "Simulated camera".to_string(),
                },
                false,
            )
            .await;
        manager.connect_device(id).await.expect("camera connects");
        start_long_wait(AssignedDevices {
            camera_id: Some(id.to_string()),
            ..AssignedDevices::default()
        })
        .await;

        manager.mark_lost(id, false, "USB gone").await;
        api_sequencer_device_lost("camera".to_string()).await;
        reach(ExecutorState::Paused).await;
        assert_eq!(
            api_sequencer_device_back("camera".to_string()).await,
            Ok(false)
        );

        let mut events = crate::state::get_state().event_bus.subscribe();
        manager.connect_device(id).await.expect("camera reconnects");
        let announced = loop {
            match events.try_recv() {
                Ok(event) => {
                    if let EventPayload::Equipment(EquipmentEvent::Connected {
                        device_id, ..
                    }) = &event.payload
                    {
                        if device_id == id {
                            break true;
                        }
                    }
                }
                Err(_) => break false,
            }
        };
        assert!(announced, "the manager announced the camera's return");
        assert_eq!(
            api_sequencer_device_back("camera".to_string()).await,
            Ok(true)
        );
        reach(ExecutorState::Running).await;

        stop().await;
        skotiq_sequencer::get_executor()
            .write()
            .await
            .set_devices(AssignedDevices::default());
        manager
            .disconnect_device(id)
            .await
            .expect("camera released");
        manager.unregister_device(id).await;
    }
}
