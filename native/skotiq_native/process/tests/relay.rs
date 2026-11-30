//! A program run through the relay reports how it exited even when another
//! part of the process collected the relay first, as the Dart VM does.
#![cfg(unix)]

use skotiq_process::{Finished, Program};
use std::time::Duration;

fn shell(script: &str) -> Program {
    let mut program = Program::new("sh").expect("sh");
    program.args(["-c", script]);
    program
}

#[test]
fn the_exit_code_arrives_when_the_relay_was_collected_elsewhere() {
    let running = shell("echo out; exit 3").spawn().expect("spawn");
    let relay = running.process_group() as libc::pid_t;
    let mut status = 0;
    // What the Dart VM's reaper does: collect the child before we can.
    // SAFETY: `relay` is our child and `status` outlives the call.
    let collected = unsafe { libc::waitpid(relay, &mut status, 0) };
    assert_eq!(collected, relay);

    let Finished::Exited(output) = running.wait(None).expect("wait") else {
        panic!("no time limit was given");
    };
    assert_eq!(output.status.code(), Some(3));
    assert_eq!(output.stdout, b"out\n");
}

#[test]
fn a_program_past_its_limit_is_killed_with_what_it_started() {
    let running = shell("sleep 30 & sleep 30").spawn().expect("spawn");
    let group = running.process_group() as libc::pid_t;

    let finished = running
        .wait(Some(Duration::from_millis(200)))
        .expect("wait");

    assert!(matches!(finished, Finished::TimedOut));
    // Killed processes linger until their new parent collects them.
    let deadline = std::time::Instant::now() + Duration::from_secs(2);
    // SAFETY: signal 0 only asks whether any process of the group exists.
    while unsafe { libc::kill(-group, 0) } == 0 {
        assert!(
            std::time::Instant::now() < deadline,
            "the program's group outlived its time limit"
        );
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn a_program_that_is_not_installed_is_not_found() {
    let error = Program::new("skotiq-no-such-program")
        .err()
        .expect("not found");
    assert_eq!(error.kind(), std::io::ErrorKind::NotFound);
}

#[test]
fn a_program_told_to_stop_is_killed_with_what_it_started() {
    let running = shell("sleep 30 & sleep 30").spawn().expect("spawn");
    let group = running.process_group() as libc::pid_t;
    let stop = std::sync::atomic::AtomicBool::new(true);

    let finished = running.wait_or_stop(None, &stop).expect("wait");

    assert!(matches!(finished, Finished::Stopped));
    let deadline = std::time::Instant::now() + Duration::from_secs(2);
    // SAFETY: signal 0 only asks whether any process of the group exists.
    while unsafe { libc::kill(-group, 0) } == 0 {
        assert!(
            std::time::Instant::now() < deadline,
            "the program's group outlived its stop"
        );
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// A launched program runs on after the launch returns, with nothing
/// waiting for it.
#[test]
fn a_launched_program_runs_on_its_own() {
    let dir = std::env::temp_dir().join(format!("skotiq-launch-{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("dir");
    let marker = dir.join("ran");
    let script = format!("sleep 0.2; touch '{}'", marker.display());
    shell(&script).launch().expect("launch");
    assert!(!marker.exists(), "the launch waited for the program");
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    while !marker.exists() && std::time::Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(50));
    }
    assert!(marker.exists(), "the launched program did not run");
    std::fs::remove_dir_all(&dir).expect("clean up");
}
