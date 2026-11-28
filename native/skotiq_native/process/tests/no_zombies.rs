//! With no reaper in the host, the relays are still collected. Alone in its
//! binary: it asks whether the process has any children left.
#![cfg(unix)]

use skotiq_process::Program;

#[test]
fn runs_leave_no_child_behind() {
    for _ in 0..5 {
        let mut program = Program::new("true").expect("true");
        program.arg("x");
        assert!(program.output().expect("run").status.success());
    }
    let mut status = 0;
    // SAFETY: `status` outlives the call.
    let left = unsafe { libc::waitpid(-1, &mut status, libc::WNOHANG) };
    assert_eq!(left, -1, "a relay was left uncollected");
}
