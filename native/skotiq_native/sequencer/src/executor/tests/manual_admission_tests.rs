//! A manual one-shot operation (autofocus, backlash calibration, centering,
//! polar alignment) asks the executor before it touches the rig: refused
//! with a reason while the run drives the rig, let in on a paused run under
//! an action hold so nothing resumes the run beneath it, and let in freely
//! with no run.

use super::action_hold_tests::{running_executor, wait_for};
use super::*;

const ACTIONS: [ManualAction; 4] = [
    ManualAction::Autofocus,
    ManualAction::BacklashCalibration,
    ManualAction::Centering,
    ManualAction::PolarAlignment,
];

#[tokio::test]
async fn a_running_run_refuses_every_manual_operation_with_a_reason() {
    let mut executor = running_executor().await;
    let handle = executor.handle();
    for action in ACTIONS {
        match handle.admit_manual(action).await {
            Err(ManualRefusal::RunUnderWay(reason)) => {
                assert!(reason.contains("Pause it"), "{action:?}: {reason}")
            }
            other => panic!("{action:?} during a running run: {other:?}"),
        }
    }
    assert!(!handle.held_by_action());
    assert_eq!(executor.get_state().await, ExecutorState::Running);
    executor.stop().await.expect("stops");
}

#[tokio::test]
async fn a_paused_run_is_held_for_the_operation_and_left_paused_after_it() {
    let mut executor = running_executor().await;
    let handle = executor.handle();
    handle.pause_from(None).await.expect("pauses");
    wait_for(&executor, ExecutorState::Paused).await;

    let admitted = handle
        .admit_manual(ManualAction::Autofocus)
        .await
        .expect("a paused run lets a manual autofocus in");
    assert!(handle.held_by_action());
    assert_eq!(handle.resume().await, Err(RunCommandError::HeldByAction));

    drop(admitted);
    assert!(!handle.held_by_action());
    tokio::time::sleep(std::time::Duration::from_millis(200)).await;
    assert_eq!(executor.get_state().await, ExecutorState::Paused);
    executor.stop().await.expect("stops");
}

#[tokio::test]
async fn a_run_tonight_holds_keeps_its_holder_through_the_operation() {
    let mut executor = running_executor().await;
    let handle = executor.handle();
    handle.hold_for_action("tonight").await.expect("hold taken");
    wait_for(&executor, ExecutorState::Paused).await;

    let admitted = handle
        .admit_manual(ManualAction::Centering)
        .await
        .expect("the action Tonight paused the run for is let in");
    drop(admitted);
    assert!(
        handle.held_by_action(),
        "the operation's end must not release Tonight's hold"
    );
    assert_eq!(handle.end_action_hold("tonight"), Ok(HoldEnd::Resume));
    executor.stop().await.expect("stops");
}

#[tokio::test]
async fn with_no_run_an_operation_is_let_in_once_per_class() {
    let executor = SequenceExecutor::new();
    let handle = executor.handle();
    let focus = handle
        .admit_manual(ManualAction::Autofocus)
        .await
        .expect("idle");
    assert_eq!(
        handle
            .admit_manual(ManualAction::BacklashCalibration)
            .await
            .err(),
        Some(ManualRefusal::Busy)
    );
    let _centering = handle
        .admit_manual(ManualAction::Centering)
        .await
        .expect("another class");
    drop(focus);
    assert!(handle.admit_manual(ManualAction::Autofocus).await.is_ok());
    assert!(!handle.held_by_action());
}

#[tokio::test]
async fn a_recovering_or_stopping_run_refuses_too() {
    for state in [ExecutorState::Recovering, ExecutorState::Stopping] {
        let executor = SequenceExecutor::new();
        let handle = executor.handle();
        handle.shared.run_state.force(state);
        assert!(
            matches!(
                handle.admit_manual(ManualAction::PolarAlignment).await,
                Err(ManualRefusal::RunUnderWay(_))
            ),
            "{state:?}"
        );
        assert!(!handle
            .admissions()
            .is_held(crate::admission::AdmissionClass::Polar));
    }
}

/// A run started while a manual one-shot operation is under way is refused
/// with what holds the rig, and starts once the operation has ended.
#[tokio::test]
async fn a_run_start_during_a_manual_operation_is_refused() {
    let mut sequence = SequenceDefinition::new("After the operation".to_string());
    sequence.nodes.push(crate::NodeDefinition {
        id: "wait".to_string(),
        name: "Wait".to_string(),
        node_type: NodeType::Delay(crate::DelayConfig { seconds: 120.0 }),
        enabled: true,
        children: vec![],
    });
    sequence.root_node_id = Some("wait".to_string());
    let mut executor = SequenceExecutor::new();
    executor.set_device_ops(Arc::new(crate::device_ops::NullDeviceOps));
    executor.load_sequence(sequence).expect("sequence loads");
    let handle = executor.handle();

    let admitted = handle
        .admit_manual(ManualAction::Centering)
        .await
        .expect("no run: the centering is let in");
    match executor.start().await {
        Err(StartError::Refused(reason)) => {
            assert!(reason.contains("a centering is under way"), "{reason}")
        }
        other => panic!("a start during a manual centering: {other:?}"),
    }
    assert_eq!(executor.get_state().await, ExecutorState::Idle);

    drop(admitted);
    executor
        .start()
        .await
        .expect("the run starts after the operation");
    executor.stop().await.expect("stops");
}

const COMMANDS: [OperatorCommand; 6] = [
    OperatorCommand::Jog,
    OperatorCommand::Slew,
    OperatorCommand::Home,
    OperatorCommand::FocuserMove,
    OperatorCommand::RotatorMove,
    OperatorCommand::FilterChange,
];

/// A device move by hand is refused while the run drives the rig, with
/// what to do instead, and the refusal leaves the run as it was.
#[tokio::test]
async fn a_running_run_refuses_every_move_by_hand_with_a_reason() {
    let mut executor = running_executor().await;
    let handle = executor.handle();
    for command in COMMANDS {
        match handle.admit_operator_command(command).await {
            Err(ManualRefusal::RunUnderWay(reason)) => {
                assert!(reason.contains("Pause it to"), "{command:?}: {reason}")
            }
            other => panic!("{command:?} during a running run: {other:?}"),
        }
    }
    assert_eq!(
        handle
            .admit_operator_command(OperatorCommand::FocuserMove)
            .await
            .err(),
        Some(ManualRefusal::RunUnderWay(
            "A sequence is running. Pause it to move the focuser by hand.".to_string()
        ))
    );
    assert!(!handle.held_by_action());
    assert_eq!(executor.get_state().await, ExecutorState::Running);
    executor.stop().await.expect("stops");
}

#[tokio::test]
async fn a_recovering_or_stopping_run_refuses_a_move_by_hand() {
    for state in [ExecutorState::Recovering, ExecutorState::Stopping] {
        let executor = SequenceExecutor::new();
        let handle = executor.handle();
        handle.shared.run_state.force(state);
        assert!(
            matches!(
                handle.admit_operator_command(OperatorCommand::Slew).await,
                Err(ManualRefusal::RunUnderWay(_))
            ),
            "{state:?}"
        );
    }
}

/// On a paused run a move by hand holds the run until the move's hold
/// drops; the run stays paused after it. Moves do not block each other.
#[tokio::test]
async fn a_paused_run_is_held_for_a_move_by_hand() {
    let mut executor = running_executor().await;
    let handle = executor.handle();
    handle.pause_from(None).await.expect("pauses");
    wait_for(&executor, ExecutorState::Paused).await;

    let focuser = handle
        .admit_operator_command(OperatorCommand::FocuserMove)
        .await
        .expect("a paused run lets a focuser move in");
    assert!(focuser.holds_the_run());
    assert_eq!(handle.resume().await, Err(RunCommandError::HeldByAction));
    let wheel = handle
        .admit_operator_command(OperatorCommand::FilterChange)
        .await
        .expect("a second move is let in beside the first");
    assert!(wheel.holds_the_run(), "queued behind the focuser's hold");

    drop(wheel);
    assert!(handle.held_by_action());
    drop(focuser);
    assert!(!handle.held_by_action());
    tokio::time::sleep(std::time::Duration::from_millis(200)).await;
    assert_eq!(executor.get_state().await, ExecutorState::Paused);
    executor.stop().await.expect("stops");
}

#[tokio::test]
async fn with_no_run_a_move_by_hand_holds_nothing() {
    let executor = SequenceExecutor::new();
    let handle = executor.handle();
    for command in COMMANDS {
        let hold = handle
            .admit_operator_command(command)
            .await
            .expect("no run: let in");
        assert!(!hold.holds_the_run(), "{command:?}");
    }
    assert!(!handle.held_by_action());
}

/// A move by hand on a run another action holds (the app's own command
/// hold, Tonight's) takes the hold over when that action lets go, so the run
/// is not let go while the device still moves. The action's end is then owed
/// no resume: the run stays paused.
#[tokio::test]
async fn a_held_run_passes_to_the_move_when_the_holder_lets_go() {
    let mut executor = running_executor().await;
    let handle = executor.handle();
    handle.hold_for_action("tonight").await.expect("hold taken");
    wait_for(&executor, ExecutorState::Paused).await;

    let focuser = handle
        .admit_operator_command(OperatorCommand::FocuserMove)
        .await
        .expect("let in on a held run");
    assert!(focuser.holds_the_run());
    assert_eq!(handle.end_action_hold("tonight"), Ok(HoldEnd::LeavePaused));
    assert!(handle.held_by_action(), "the run was let go under the move");
    assert_eq!(handle.resume().await, Err(RunCommandError::HeldByAction));

    drop(focuser);
    assert!(!handle.held_by_action());
    tokio::time::sleep(std::time::Duration::from_millis(200)).await;
    assert_eq!(executor.get_state().await, ExecutorState::Paused);
    executor.stop().await.expect("stops");
}

/// A move that ends before the holder lets go leaves the holder's hold as it
/// was: its end still resumes the run it paused.
#[tokio::test]
async fn a_move_that_ends_first_leaves_the_holders_hold_alone() {
    let mut executor = running_executor().await;
    let handle = executor.handle();
    handle.hold_for_action("tonight").await.expect("hold taken");
    wait_for(&executor, ExecutorState::Paused).await;

    let focuser = handle
        .admit_operator_command(OperatorCommand::FocuserMove)
        .await
        .expect("let in");
    drop(focuser);
    assert!(handle.held_by_action());
    assert_eq!(handle.end_action_hold("tonight"), Ok(HoldEnd::Resume));
    executor.stop().await.expect("stops");
}
