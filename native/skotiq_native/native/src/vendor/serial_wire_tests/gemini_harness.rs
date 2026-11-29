//! The Gemini fakes on pseudo-terminals for a run against other software
//! (the upstream INDI drivers under `indiserver`). Ignored by default:
//!
//! ```sh
//! GEMINI_PTYS=/tmp/ptys cargo test -p skotiq_native --lib gemini_harness -- --ignored
//! ```
//!
//! writes `focuser=<pty>`, `panel=<pty>`, `panel_pro=<pty>`, `panel_lite=<pty>`
//! and `hub=<pty>` lines to `$GEMINI_PTYS` and serves until `$GEMINI_PTYS.stop`
//! exists or an hour has passed.

use super::gemini_fakes::{self, FocuserState, HubState, PanelModel, PanelState};
use super::FakeMount;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

#[test]
#[ignore = "serves fake Gemini devices for an INDI run; see the module header"]
fn gemini_harness() {
    let out = std::env::var("GEMINI_PTYS").expect("GEMINI_PTYS names the file to write");
    let panel = |model| {
        let mut state = PanelState::new(model);
        state.travel = Duration::from_secs(2);
        FakeMount::spawn(b'#', gemini_fakes::flat_panel(Arc::new(Mutex::new(state))))
    };
    let focuser = FakeMount::spawn(
        b'#',
        // A driver polls many times a second while a focuser moves; at
        // 100 steps a read a long move takes long enough to halt.
        gemini_fakes::focuser(Arc::new(Mutex::new(FocuserState {
            steps_per_read: 100,
            ..FocuserState::default()
        }))),
    );
    let rev2 = panel(PanelModel::Rev2);
    let pro = panel(PanelModel::Pro);
    let lite = panel(PanelModel::Lite);
    let hub = FakeMount::spawn_ticking(
        b'#',
        gemini_fakes::power_hub(Arc::new(Mutex::new(HubState::default()))),
        Some(Duration::from_secs(3)),
    );
    std::fs::write(
        &out,
        format!(
            "focuser={}\npanel={}\npanel_pro={}\npanel_lite={}\nhub={}\n",
            focuser.path, rev2.path, pro.path, lite.path, hub.path
        ),
    )
    .expect("write the pty list");

    let stop = format!("{out}.stop");
    let started = Instant::now();
    while !std::path::Path::new(&stop).exists() && started.elapsed() < Duration::from_secs(3600) {
        std::thread::sleep(Duration::from_millis(200));
    }
    for (name, fake) in [
        ("focuser", &focuser),
        ("panel", &rev2),
        ("panel_pro", &pro),
        ("panel_lite", &lite),
        ("hub", &hub),
    ] {
        std::fs::write(format!("{out}.{name}.log"), fake.lines().join("\n"))
            .expect("write the transcript");
    }
}
