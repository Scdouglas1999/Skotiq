//! The host's case: a thread collects every child with a plain `wait()`
//! while one child of its own runs, as the Dart VM's exit-code handler does
//! (runtime/bin/process_linux.cc). Alone in its binary: the thread would
//! collect other tests' children.
#![cfg(unix)]

use skotiq_process::Program;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

#[test]
fn every_run_reports_its_exit_code_under_a_reaper() {
    let mut own_child = std::process::Command::new("sleep")
        .arg("60")
        .spawn()
        .expect("spawn the reaper's own child");
    let stop = Arc::new(AtomicBool::new(false));
    let reaper = {
        let stop = stop.clone();
        std::thread::spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                let mut status = 0;
                // SAFETY: `status` outlives the call.
                if unsafe { libc::wait(&mut status) } < 0 {
                    std::thread::sleep(std::time::Duration::from_millis(1));
                }
            }
        })
    };

    for run in 0..40 {
        let mut program = Program::new("sh").expect("sh");
        program.args(["-c", "sleep 0.02; echo done; exit 7"]);
        let output = program
            .output()
            .unwrap_or_else(|e| panic!("run {run}: {e}"));
        assert_eq!(output.status.code(), Some(7), "run {run}");
        assert_eq!(output.stdout, b"done\n", "run {run}");
    }

    stop.store(true, Ordering::Relaxed);
    let _ = own_child.kill();
    reaper.join().expect("reaper");
    // The reaper may have collected it already.
    let _ = own_child.wait();
}
