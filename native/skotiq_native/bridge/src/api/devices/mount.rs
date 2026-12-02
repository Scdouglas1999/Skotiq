use crate::device::{MountSite, MountSiteCapabilities, MountStatus, MountTimeInfo};
use crate::device_manager::get_device_manager;
use crate::error::SkotiqError;
use crate::util::operator_command;
use skotiq_sequencer::OperatorCommand;

/// Get mount status
pub async fn api_get_mount_status(device_id: String) -> Result<MountStatus, SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_get_status(&device_id)
        .await
        .map_err(SkotiqError::from)
}

/// What the guider did when a mount move started here asked it to stop.
///
/// Every mount move an operator or an API client starts stops a guider that
/// is guiding first ([`skotiq_sequencer::stop_guider_for_move`]). When the
/// guider cannot be asked or does not stop in time, a park and a home go
/// ahead, because getting the mount safe outranks a guide star; a GoTo is
/// refused unless its caller already accepted moving with the guider silent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MountMoveGuider {
    /// No guider was guiding.
    Idle,
    /// Guiding was stopped before the move. It is not started again.
    Stopped,
    /// The guider did not answer and the mount moved without stopping it.
    Unanswered { reason: String },
    /// The guider did not answer and the mount was not moved.
    Refused { reason: String },
}

/// Whether a move goes ahead when the guider is not answering.
#[derive(Clone, Copy, PartialEq, Eq)]
enum SilentGuider {
    Moves,
    Refuses,
}

fn guider_outcome(
    guider: skotiq_sequencer::GuiderForMove,
    silent: SilentGuider,
) -> MountMoveGuider {
    use skotiq_sequencer::GuiderForMove;
    match guider {
        GuiderForMove::Idle => MountMoveGuider::Idle,
        GuiderForMove::Stopped => MountMoveGuider::Stopped,
        GuiderForMove::NotAnswering(reason) => match silent {
            SilentGuider::Moves => MountMoveGuider::Unanswered { reason },
            SilentGuider::Refuses => MountMoveGuider::Refused { reason },
        },
    }
}

/// Stop the guider for a `what` this API was asked for, and say whether the
/// move may go.
async fn clear_guider_for(what: &str, silent: SilentGuider) -> MountMoveGuider {
    let ops = crate::unified_device_ops::create_unified_device_ops();
    let guider = skotiq_sequencer::stop_guider_for_move(
        &ops,
        what,
        skotiq_sequencer::GuidingStopReason::Operator,
    )
    .await;
    guider_outcome(guider, silent)
}

fn silent_guider(guider_silent_ok: bool) -> SilentGuider {
    if guider_silent_ok {
        SilentGuider::Moves
    } else {
        SilentGuider::Refuses
    }
}

/// Slew the mount to coordinates, stopping the guider first. With the guider
/// not answering the slew is refused, unless `guider_silent_ok` says the
/// operator chose to move anyway. Refused while a run drives the rig.
pub async fn api_mount_slew_to_coordinates(
    device_id: String,
    ra: f64,
    dec: f64,
    guider_silent_ok: bool,
) -> Result<MountMoveGuider, SkotiqError> {
    let _admitted = operator_command::admit(OperatorCommand::Slew).await?;
    let guider = clear_guider_for("GoTo", silent_guider(guider_silent_ok)).await;
    if matches!(guider, MountMoveGuider::Refused { .. }) {
        return Ok(guider);
    }
    let mgr = get_device_manager();
    mgr.mount_slew(&device_id, ra, dec)
        .await
        .map_err(SkotiqError::from)?;
    Ok(guider)
}

/// Sync mount to coordinates
pub async fn api_mount_sync_to_coordinates(
    device_id: String,
    ra: f64,
    dec: f64,
) -> Result<(), SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_sync(&device_id, ra, dec)
        .await
        .map_err(SkotiqError::from)
}

/// Park the mount, stopping the guider first. A guider that does not answer
/// never keeps the mount from parking. A park `for_safety` (weather, an
/// unsafe rig) does not ask the guider at all: it must not wait on anything.
pub async fn api_mount_park(
    device_id: String,
    for_safety: bool,
) -> Result<MountMoveGuider, SkotiqError> {
    let guider = if for_safety {
        MountMoveGuider::Idle
    } else {
        let ops = crate::unified_device_ops::create_unified_device_ops();
        let guider = skotiq_sequencer::stop_guider_for_park(
            &ops,
            skotiq_sequencer::GuidingStopReason::Operator,
        )
        .await;
        guider_outcome(guider, SilentGuider::Moves)
    };
    let mgr = get_device_manager();
    mgr.mount_park(&device_id)
        .await
        .map_err(SkotiqError::from)?;
    Ok(guider)
}

/// Unpark the mount
pub async fn api_mount_unpark(device_id: String) -> Result<(), SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_unpark(&device_id)
        .await
        .map_err(SkotiqError::from)
}

/// Abort mount slew
pub async fn mount_abort(device_id: String) -> Result<(), SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_abort(&device_id).await.map_err(SkotiqError::from)
}

/// Set mount tracking
///
/// A stop sent from here while a run is active is the operator's, so the run
/// is told before the mount stops: it pauses instead of reading the stop as
/// the mount's tracking limit. The run's own commands go through device ops,
/// not this call.
pub async fn api_mount_set_tracking(device_id: String, enabled: u8) -> Result<(), SkotiqError> {
    if enabled == 0 {
        // Never wait on the executor lock to stop a mount.
        skotiq_sequencer::executor_handle()
            .note_operator_tracking_stop()
            .await;
    }
    let mgr = get_device_manager();
    mgr.mount_set_tracking(&device_id, enabled != 0)
        .await
        .map_err(SkotiqError::from)
}

/// Set mount tracking rate (0=Sidereal, 1=Lunar, 2=Solar, 3=King)
pub async fn mount_set_tracking_rate(device_id: String, rate: i32) -> Result<(), SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_set_tracking_rate(&device_id, rate)
        .await
        .map_err(SkotiqError::from)
}

/// Pulse guide the mount in a direction for a duration
pub async fn api_mount_pulse_guide(
    device_id: String,
    direction: String,
    duration_ms: i32,
) -> Result<(), SkotiqError> {
    tracing::info!(
        target: "skotiq_bridge::api::devices::mount",
        "Pulse guiding {} for {}ms in direction {}",
        device_id,
        duration_ms,
        direction
    );

    match direction.to_lowercase().as_str() {
        "north" | "n" | "south" | "s" | "east" | "e" | "west" | "w" => {}
        _ => {
            return Err(SkotiqError::invalid_parameter(format!(
                "Unknown direction: {}",
                direction
            )))
        }
    };

    let mgr = get_device_manager();
    mgr.mount_pulse_guide(&device_id, direction, duration_ms as u32)
        .await
        .map_err(SkotiqError::from)
}

/// Move mount axis at specified rate (degrees/second)
/// axis: 0=RA/Azimuth (primary), 1=Dec/Altitude (secondary)
/// rate: degrees per second (positive = N/E, negative = S/W), 0 to stop
/// rate_index: one of the mount's fixed move rates (`MoveRate::index`); the
/// mount then takes only the sign of `rate`
///
/// A nudge is refused while a run drives the rig, before anything else is
/// touched. One let in stops a guider that is guiding first, as every other
/// move this API starts does: PHD2 would otherwise pull against it. A guider
/// that does not answer never holds the nudge back. Stopping the axis
/// (rate 0) is never refused and does not ask the guider.
pub async fn mount_move_axis(
    device_id: String,
    axis: i32,
    rate: f64,
    rate_index: Option<u32>,
) -> Result<(), SkotiqError> {
    move_axis(
        &device_id,
        axis,
        rate,
        rate_index,
        || operator_command::admit(OperatorCommand::Jog),
        || clear_guider_for("MoveAxis", SilentGuider::Moves),
    )
    .await
}

async fn move_axis<A, AFut, H, F, Fut>(
    device_id: &str,
    axis: i32,
    rate: f64,
    rate_index: Option<u32>,
    admit: A,
    clear_guider: F,
) -> Result<(), SkotiqError>
where
    A: FnOnce() -> AFut,
    AFut: std::future::Future<Output = Result<H, SkotiqError>>,
    F: FnOnce() -> Fut,
    Fut: std::future::Future<Output = MountMoveGuider>,
{
    let _admitted = if rate != 0.0 {
        let admitted = admit().await?;
        clear_guider().await;
        Some(admitted)
    } else {
        None
    };
    get_device_manager()
        .mount_move_axis_at(device_id, axis, rate, rate_index)
        .await
        .map_err(SkotiqError::from)
}

/// Slew mount to alt/az coordinates (altitude in degrees, azimuth in
/// degrees), under the same rules as [`api_mount_slew_to_coordinates`].
pub async fn mount_slew_alt_az(
    device_id: String,
    altitude: f64,
    azimuth: f64,
    guider_silent_ok: bool,
) -> Result<MountMoveGuider, SkotiqError> {
    let _admitted = operator_command::admit(OperatorCommand::Slew).await?;
    let guider = clear_guider_for("GoTo", silent_guider(guider_silent_ok)).await;
    if matches!(guider, MountMoveGuider::Refused { .. }) {
        return Ok(guider);
    }
    let mgr = get_device_manager();
    mgr.mount_slew_alt_az(&device_id, altitude, azimuth)
        .await
        .map_err(SkotiqError::from)?;
    Ok(guider)
}

/// Send the mount to its home position, stopping the guider first. A guider
/// that does not answer never keeps the mount from homing. Refused while a
/// run drives the rig.
pub async fn mount_find_home(device_id: String) -> Result<MountMoveGuider, SkotiqError> {
    let _admitted = operator_command::admit(OperatorCommand::Home).await?;
    let guider = clear_guider_for("home", SilentGuider::Moves).await;
    let mgr = get_device_manager();
    mgr.mount_find_home(&device_id)
        .await
        .map_err(SkotiqError::from)?;
    Ok(guider)
}

/// Store the mount's current position as its park position
pub async fn mount_set_park(device_id: String) -> Result<(), SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_set_park(&device_id)
        .await
        .map_err(SkotiqError::from)
}

/// Which site/time directions this mount can honor.
///
/// The reconciliation card asks the operator which way to copy; asking about a
/// direction the driver will refuse wastes their decision.
pub async fn mount_site_capabilities(
    device_id: String,
) -> Result<MountSiteCapabilities, SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_site_capabilities(&device_id)
        .await
        .map_err(SkotiqError::from)
}

/// Read the site the mount itself is configured for.
pub async fn mount_get_site(device_id: String) -> Result<MountSite, SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_get_site(&device_id)
        .await
        .map_err(SkotiqError::from)
}

/// Write a site into the mount. Longitude is EAST-positive.
pub async fn mount_set_site(
    device_id: String,
    latitude_deg: f64,
    longitude_deg: f64,
    elevation_m: Option<f64>,
) -> Result<(), SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_set_site(
        &device_id,
        MountSite {
            latitude_deg,
            longitude_deg,
            elevation_m,
        },
    )
    .await
    .map_err(SkotiqError::from)
}

/// Read the mount's clock.
pub async fn mount_get_time(device_id: String) -> Result<MountTimeInfo, SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_get_time(&device_id)
        .await
        .map_err(SkotiqError::from)
}

/// Write a clock into the mount. `utc_offset_hours` is east of UTC in the
/// ordinary sense (US Eastern Standard is -5.0).
pub async fn mount_set_time(
    device_id: String,
    utc_unix_seconds: i64,
    utc_offset_hours: f64,
) -> Result<(), SkotiqError> {
    let mgr = get_device_manager();
    mgr.mount_set_time(
        &device_id,
        MountTimeInfo {
            utc_unix_seconds,
            utc_offset_hours,
        },
    )
    .await
    .map_err(SkotiqError::from)
}

#[cfg(test)]
mod tests {
    use super::{api_mount_set_tracking, api_mount_slew_to_coordinates, mount_move_axis};
    use crate::api::sequencer::lifecycle::{api_sequencer_start, api_sequencer_stop};
    use crate::device::{DeviceInfo, DeviceKind, DriverType};
    use crate::device_manager::get_device_manager;
    use crate::error::SkotiqError;
    use crate::simulator::guiding::{reset_sim_guide_offset, sim_guide_offset};
    use crate::simulator::mount::get_sim_mount;
    use crate::simulator::sim_singleton_test_lock;
    use skotiq_sequencer::{
        DelayConfig, ExecutorState, NodeDefinition, NodeType, SequenceDefinition,
    };

    const MOUNT: &str = "sim_mount_1";

    async fn connect_tracking_sim_mount() {
        let info = DeviceInfo {
            id: MOUNT.to_string(),
            name: "Simulated Mount".to_string(),
            device_type: DeviceKind::Mount,
            driver_type: DriverType::Simulator,
            description: "Simulator under test".to_string(),
            driver_version: "1.0".to_string(),
            serial_number: None,
            unique_id: None,
            display_name: "Simulated Mount".to_string(),
        };
        let manager = get_device_manager();
        crate::simulator::register_connected(manager, info.clone()).await;
        manager
            .connect_simulator(&info)
            .await
            .expect("the simulator connects");
        let mut mount = get_sim_mount().write().await;
        mount.status.parked = false;
        mount.status.slewing = false;
        mount.status.tracking = true;
    }

    /// Start a run of one long wait on the process-wide executor, with no
    /// devices, and wait until it runs.
    async fn start_long_wait_run() {
        let mut sequence = SequenceDefinition::new("Long wait".to_string());
        sequence.nodes.push(NodeDefinition {
            id: "wait".to_string(),
            name: "Wait".to_string(),
            node_type: NodeType::Delay(DelayConfig { seconds: 120.0 }),
            enabled: true,
            children: vec![],
        });
        sequence.root_node_id = Some("wait".to_string());
        {
            let mut executor = skotiq_sequencer::get_executor().write().await;
            executor.set_device_ops(std::sync::Arc::new(
                skotiq_sequencer::device_ops::NullDeviceOps,
            ));
            // The run's monitor must not read the null mount's tracking and
            // clear the stop before it is checked.
            let devices = executor.devices();
            executor.set_devices(skotiq_sequencer::AssignedDevices {
                mount_id: None,
                ..devices
            });
            executor.load_sequence(sequence).expect("sequence loads");
        }
        api_sequencer_start().await.expect("run starts");
        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(10);
        while skotiq_sequencer::executor_handle().state() != ExecutorState::Running {
            assert!(
                tokio::time::Instant::now() < deadline,
                "the run never started"
            );
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    }

    /// Tracking switched off from Skotiq's mount controls (the app and the
    /// headless host both call this function) during a run is the operator's
    /// stop. The run has to hear of it before the mount stops; otherwise a
    /// stop on the west side near transit reads as the mount's tracking limit
    /// and the run flips the mount.
    #[tokio::test]
    async fn a_tracking_stop_from_the_app_during_a_run_is_the_operators() {
        let _serialized = sim_singleton_test_lock().lock().await;
        connect_tracking_sim_mount().await;

        start_long_wait_run().await;

        api_mount_set_tracking(MOUNT.to_string(), 0)
            .await
            .expect("tracking stops");
        let operator_stopped = {
            let executor = skotiq_sequencer::executor_handle();
            let state = executor.trigger_manager().read().await.state();
            let stopped = state.read().await.tracking.operator_stopped();
            stopped
        };
        api_sequencer_stop(None).await.expect("run stops");

        assert!(
            operator_stopped,
            "the run was not told the stop was the operator's"
        );
        assert!(!get_sim_mount().read().await.status.tracking);
    }

    /// Register and connect a simulated mount in the process-wide DeviceManager,
    /// the way discovery plus a connect does for a real one.
    async fn attach_sim_mount(device_id: &str) {
        let info = DeviceInfo {
            id: device_id.to_string(),
            name: "Simulated Mount".to_string(),
            device_type: DeviceKind::Mount,
            driver_type: DriverType::Simulator,
            description: "Simulated mount".to_string(),
            driver_version: "1.0".to_string(),
            serial_number: None,
            unique_id: None,
            display_name: "Simulated Mount".to_string(),
        };
        crate::simulator::register_connected(get_device_manager(), info).await;
        get_sim_mount().write().await.status.connected = true;
    }

    /// A manual guide nudge must move the field, not just sleep: it silently
    /// regressed to a no-op once before, returning "ok" and leaving the stars
    /// where they were.
    #[tokio::test]
    async fn api_pulse_guide_moves_the_simulated_field() {
        let _serialized = sim_singleton_test_lock().lock().await;
        attach_sim_mount("sim_mount_pulse").await;
        reset_sim_guide_offset().await;
        let before = *sim_guide_offset().read().await;
        super::api_mount_pulse_guide("sim_mount_pulse".to_string(), "east".to_string(), 1000)
            .await
            .expect("simulated pulse guide should succeed");
        let after = *sim_guide_offset().read().await;
        assert!(
            after.0 - before.0 > 0.2,
            "api-layer east pulse moved the field only {:.4}px",
            after.0 - before.0
        );
        reset_sim_guide_offset().await;
    }

    /// An unknown direction must be rejected rather than silently sleeping —
    /// and rejected for THAT reason, not because the device is missing.
    #[tokio::test]
    async fn api_pulse_guide_rejects_an_unknown_direction() {
        attach_sim_mount("sim_mount_direction").await;
        let result = super::api_mount_pulse_guide(
            "sim_mount_direction".to_string(),
            "widdershins".to_string(),
            10,
        )
        .await;
        let err = result.expect_err("unknown direction should be an error");
        assert!(
            err.to_string().contains("direction: widdershins"),
            "expected a direction rejection, got: {err}"
        );
    }

    /// A nudge asks the guider to stop before the axis moves; the
    /// stop of the axis does not.
    #[tokio::test]
    async fn a_nudge_stops_the_guider_first_and_stopping_the_axis_does_not() {
        use std::sync::atomic::{AtomicU32, Ordering};
        let asked = AtomicU32::new(0);
        let clear = || async {
            asked.fetch_add(1, Ordering::SeqCst);
            super::MountMoveGuider::Stopped
        };
        let admit = || async { Ok(()) };
        assert!(
            super::move_axis("no_such_mount", 0, 0.5, None, admit, clear)
                .await
                .is_err()
        );
        assert_eq!(asked.load(Ordering::SeqCst), 1, "a nudge stops the guider");
        assert!(
            super::move_axis("no_such_mount", 0, 0.0, None, admit, clear)
                .await
                .is_err()
        );
        assert_eq!(
            asked.load(Ordering::SeqCst),
            1,
            "stopping the axis leaves the guider alone"
        );
    }

    /// A nudge the run refuses touches nothing: the guider is not asked to
    /// stop and the mount is not sent the move. Stopping the axis is never
    /// asked about.
    #[tokio::test]
    async fn a_refused_nudge_leaves_the_guider_and_the_mount_alone() {
        use std::sync::atomic::{AtomicU32, Ordering};
        let admitted = AtomicU32::new(0);
        let cleared = AtomicU32::new(0);
        let refuse = || async {
            admitted.fetch_add(1, Ordering::SeqCst);
            Err::<(), _>(SkotiqError::refused(
                crate::error::ErrorKind::ExecutorNotIdle,
                "A sequence is running.",
            ))
        };
        let clear = || async {
            cleared.fetch_add(1, Ordering::SeqCst);
            super::MountMoveGuider::Stopped
        };
        let refused = super::move_axis("no_such_mount", 0, 0.5, None, refuse, clear)
            .await
            .expect_err("refused");
        assert_eq!(refused.kind, crate::error::ErrorKind::ExecutorNotIdle);
        assert_eq!(cleared.load(Ordering::SeqCst), 0);
        assert!(
            super::move_axis("no_such_mount", 0, 0.0, None, refuse, clear)
                .await
                .is_err_and(|error| error.kind != crate::error::ErrorKind::ExecutorNotIdle)
        );
        assert_eq!(
            admitted.load(Ordering::SeqCst),
            1,
            "a stop is never refused"
        );
    }

    /// While a run drives the rig, a nudge from the app is refused and the
    /// mount never moves; stopping the axis still goes through.
    #[tokio::test]
    async fn a_nudge_during_a_running_run_is_refused_and_the_mount_never_moves() {
        let _serialized = sim_singleton_test_lock().lock().await;
        connect_tracking_sim_mount().await;
        start_long_wait_run().await;

        let refused = mount_move_axis(MOUNT.to_string(), 0, 1.0, None).await;
        let moving = get_sim_mount().read().await.status.slewing;
        let stop = mount_move_axis(MOUNT.to_string(), 0, 0.0, None).await;
        let slew = api_mount_slew_to_coordinates(MOUNT.to_string(), 5.0, 20.0, true).await;
        api_sequencer_stop(None).await.expect("run stops");

        let refused = refused.expect_err("a nudge during a running run");
        assert_eq!(refused.kind, crate::error::ErrorKind::ExecutorNotIdle);
        assert!(
            refused
                .message
                .contains("Pause it to jog the mount by hand"),
            "{}",
            refused.message
        );
        assert!(!moving, "the refused nudge moved the mount");
        stop.expect("stopping the axis is never refused");
        assert_eq!(
            slew.expect_err("a GoTo during a running run").kind,
            crate::error::ErrorKind::ExecutorNotIdle
        );
    }
}
