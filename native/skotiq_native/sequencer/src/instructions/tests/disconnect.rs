//! A failure a lost device caused goes to the run's disconnect recovery.

use super::*;

#[test]
fn a_failure_is_a_disconnect_when_a_lost_device_caused_it() {
    let lost = DeviceError::NotConnected {
        device: crate::device_ops::DeviceKind::Mount,
        message: "Device error 1031: Telescope is not connected".to_string(),
    };
    let result = InstructionResult::failure(format!("Slew failed: {lost}")).caused_by(&lost);
    assert_eq!(result.setback(), Some(Setback::Disconnected));
    assert_eq!(
        result.message.as_deref(),
        Some("Slew failed: The mount is not connected (Device error 1031: Telescope is not connected)")
    );

    // A lost device outranks what the instruction made of the failure.
    let parked = InstructionResult::failure_because("The mount is parked", Setback::MountParked)
        .caused_by(&lost);
    assert_eq!(parked.setback(), Some(Setback::Disconnected));

    for other in [
        DeviceError::from("Device not connected"),
        DeviceError::Timeout("Slew timed out".to_string()),
        DeviceError::Rejected("Declination out of range".to_string()),
    ] {
        let result = InstructionResult::failure(format!("Slew failed: {other}")).caused_by(&other);
        assert_eq!(result.setback(), None, "{other}");
    }
}

#[test]
fn disconnected_instruction_failure_posts_recovery_request() {
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    rt.block_on(async {
        let (tx, mut rx) = tokio::sync::mpsc::channel(1);
        let result =
            InstructionResult::failure_because("No camera connected", Setback::Disconnected);
        let status = result.log_and_get_status_with_recovery("Exposure", Some(&tx));

        assert_eq!(status, NodeStatus::Failure);
        assert_eq!(
            rx.recv().await,
            Some(crate::recovery::RecoveryCause::DeviceDisconnected)
        );
    });
}

#[test]
fn non_disconnect_failure_does_not_request_recovery() {
    let (tx, mut rx) = tokio::sync::mpsc::channel(1);
    let result = InstructionResult::failure("Plate solve returned no solution");
    let status = result.log_and_get_status_with_recovery("Center", Some(&tx));
    assert_eq!(status, NodeStatus::Failure);
    assert!(
        rx.try_recv().is_err(),
        "a non-disconnect failure must NOT trigger device-disconnect recovery"
    );
}

/// A Smart Exposure whose filter change loses the wheel is run again after
/// each recovery; the filter change's failure is reported once, not once per
/// attempt.
#[tokio::test]
async fn a_composites_lost_device_failure_is_reported_once_across_its_retries() {
    let lost = DeviceError::NotConnected {
        device: crate::device_ops::DeviceKind::FilterWheel,
        message: "the wheel is not connected".to_string(),
    };
    let scratch = scratch_dir("composite-retry");
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_filter_moves(&[lost.clone(), lost]));
    let mut ec = expose_node_execution_ctx(ops, scratch.0.clone()).await;
    let (event_tx, mut events) = tokio::sync::broadcast::channel(256);
    ec.run.event_tx = Some(event_tx);
    let (recovery_tx, mut recovery_rx) = tokio::sync::mpsc::channel(4);
    ec.run.recovery_request_tx = Some(recovery_tx);
    let generation = ec.recovery_generation.clone();
    tokio::spawn(async move {
        while recovery_rx.recv().await.is_some() {
            generation.fetch_add(1, Ordering::AcqRel);
        }
    });
    let mut smart = crate::node::RuntimeNode::from_definition(crate::NodeDefinition {
        id: "smart".to_string(),
        name: "smart".to_string(),
        node_type: NodeType::SmartExposure(crate::SmartExposureConfig {
            plans: vec![crate::FilterPlan {
                filter_name: "Ha".to_string(),
                filter_index: Some(4),
                count: 1,
                duration_secs: 0.01,
                ..crate::FilterPlan::default()
            }],
            batch_size: 1,
            ..crate::SmartExposureConfig::default()
        }),
        enabled: true,
        children: Vec::new(),
    });

    crate::node::Node::execute(&mut smart, &mut ec).await;

    let mut filter_failures = 0;
    while let Ok(event) = events.try_recv() {
        if let crate::executor::ExecutorEvent::InstructionFailed { node_name, .. } = event {
            if node_name == "Change Filter" {
                filter_failures += 1;
            }
        }
    }
    assert_eq!(filter_failures, 1);
}
