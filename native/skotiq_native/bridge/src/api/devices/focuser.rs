use crate::device::FocuserStatus;
use crate::device_manager::error::DeviceOpError;
use crate::device_manager::get_device_manager;
use crate::error::SkotiqError;
use crate::util::operator_command;
use skotiq_sequencer::OperatorCommand;

/// A move the driver refused because the focuser is moving is a busy
/// device (`DeviceBusy` over the FFI, 409 on the host), not a fault. Only
/// the app's moves: the run's own moves keep the driver's failure, which its
/// device retry takes as transient (the focuser stops moving).
fn refused_while_moving(device_id: &str, error: DeviceOpError) -> DeviceOpError {
    match error {
        DeviceOpError::Busy { detail, .. } => DeviceOpError::InvalidState {
            device_id: device_id.to_string(),
            detail,
        },
        error => error,
    }
}

/// The travel and step size as the driver reported them. A driver that did
/// not answer leaves both unknown, never a travel of 0 steps.
fn travel_reading(
    device_id: &str,
    details: Result<(i32, f64), DeviceOpError>,
) -> (Option<i32>, Option<f64>) {
    match details {
        Ok((max, step)) => (Some(max), Some(step)),
        Err(e) => {
            tracing::warn!("focuser {device_id} did not report its travel and step size: {e}");
            (None, None)
        }
    }
}

/// Get focuser status
pub async fn api_get_focuser_status(device_id: String) -> Result<FocuserStatus, SkotiqError> {
    let mgr = get_device_manager();

    let position = mgr
        .focuser_get_position(&device_id)
        .await
        .map_err(SkotiqError::from)?;
    let moving = mgr
        .focuser_is_moving(&device_id)
        .await
        .map_err(SkotiqError::from)?;
    let temperature = mgr.focuser_get_temp(&device_id).await.unwrap_or(None);
    let (max_position, step_size) =
        travel_reading(&device_id, mgr.focuser_get_details(&device_id).await);
    let is_absolute = mgr
        .focuser_is_absolute(&device_id)
        .await
        .map_err(SkotiqError::from)?;

    Ok(FocuserStatus {
        connected: true,
        position,
        moving,
        temperature,
        max_position,
        step_size,
        is_absolute,
        has_temperature: temperature.is_some(),
    })
}

/// Move focuser to position. Refused while a run drives the rig; a paused
/// run stays held until the focuser stops moving.
pub async fn api_focuser_move_to(device_id: String, position: i32) -> Result<(), SkotiqError> {
    let admitted = operator_command::admit(OperatorCommand::FocuserMove).await?;
    get_device_manager()
        .focuser_move_abs(&device_id, position)
        .await
        .map_err(|e| SkotiqError::from(refused_while_moving(&device_id, e)))?;
    hold_until_stopped(admitted, device_id);
    Ok(())
}

/// Move focuser by relative amount, under the rules of
/// [`api_focuser_move_to`].
pub async fn api_focuser_move_relative(device_id: String, delta: i32) -> Result<(), SkotiqError> {
    let admitted = operator_command::admit(OperatorCommand::FocuserMove).await?;
    get_device_manager()
        .focuser_move_rel(&device_id, delta)
        .await
        .map_err(|e| SkotiqError::from(refused_while_moving(&device_id, e)))?;
    hold_until_stopped(admitted, device_id);
    Ok(())
}

fn hold_until_stopped(admitted: skotiq_sequencer::ManualHold, device_id: String) {
    operator_command::hold_until_idle(
        admitted,
        move || {
            let device_id = device_id.clone();
            async move { get_device_manager().focuser_is_moving(&device_id).await }
        },
        operator_command::FOCUSER_IDLE_POLL,
        crate::timeout_ops::Timeouts::focuser_move(),
    );
}

/// Halt focuser
pub async fn api_focuser_halt(device_id: String) -> Result<(), SkotiqError> {
    let mgr = get_device_manager();
    mgr.focuser_halt(&device_id)
        .await
        .map_err(SkotiqError::from)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_unanswered_travel_reads_as_unknown_not_zero() {
        let failed = Err(DeviceOpError::Unsupported {
            detail: "no travel".into(),
        });
        assert_eq!(travel_reading("f1", failed), (None, None));
        assert_eq!(
            travel_reading("f1", Ok((60000, 4.0))),
            (Some(60000), Some(4.0))
        );
    }
}
