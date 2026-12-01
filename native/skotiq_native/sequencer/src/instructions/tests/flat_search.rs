//! The Flat Wizard node's exposure search against a linear panel, held to
//! the flat-wizard screen's search through `test_fixtures/flat_exposure_search.json`.

use super::*;

#[tokio::test(start_paused = true)]
async fn the_flat_wizard_searches_exposures_the_way_the_screen_does() {
    let fixture: serde_json::Value =
        skotiq_wire_fixtures::fixture_json("flat_exposure_search.json");
    for search in fixture["searches"].as_array().unwrap() {
        let number = |key: &str| search[key].as_f64().unwrap();
        let ops = Arc::new(
            ScriptedDomeRotatorOps::new().with_linear_flat_panel(number("adu_per_second")),
        );
        let mut ctx = ctx_with_ops(ops.clone()).await;
        ctx.run.rig.mount_id = None;
        ctx.run.rig.filterwheel_id = None;
        let dir = std::env::temp_dir().join(format!("sk-flat-search-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        ctx.run.rig.save_path = Some(dir.clone());
        let config = crate::FlatWizardConfig {
            panel_location: crate::PanelLocation::DuskSky,
            target_adu: number("target") as u16,
            tolerance_percent: number("tolerance_percent"),
            min_exposure: number("min"),
            max_exposure: number("max"),
            max_iterations: search["attempts"].as_u64().unwrap() as u32,
            flat_count: 1,
            ..Default::default()
        };

        let result = crate::flat_wizard::execute_flat_wizard(&config, &ctx, None).await;
        let _ = std::fs::remove_dir_all(&dir);

        let expected: Vec<f64> = search["exposures"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e.as_f64().unwrap())
            .collect();
        let durations = ops.camera_exposure_durations.lock().unwrap().clone();
        let ends = search["ends"].as_str().unwrap();
        let tests = match ends {
            "converged" => &durations[..durations.len().saturating_sub(1)],
            _ => &durations[..],
        };
        assert_eq!(tests.len(), expected.len(), "{ends}: {durations:?}");
        for (taken, wanted) in tests.iter().zip(&expected) {
            assert!(
                (taken - wanted).abs() <= 1e-9 * wanted.max(1.0),
                "{ends}: took {durations:?}, the screen takes {expected:?}"
            );
        }
        match ends {
            "converged" => assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message),
            "not_converged" => assert_eq!(result.setback(), Some(Setback::FlatsNotConverged)),
            _ => assert_eq!(result.status, NodeStatus::Failure, "{:?}", result.message),
        }
    }
}

/// Frames with no light send the search to the middle of the range and
/// leave it there; the failure says the frames were dark, not that a limit
/// was reached.
#[tokio::test(start_paused = true)]
async fn a_flat_search_on_dark_frames_says_they_read_no_light() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_linear_flat_panel(0.0));
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.mount_id = None;
    ctx.run.rig.filterwheel_id = None;
    let config = crate::FlatWizardConfig {
        panel_location: crate::PanelLocation::DuskSky,
        min_exposure: 0.01,
        max_exposure: 10.0,
        ..Default::default()
    };

    let result = crate::flat_wizard::execute_flat_wizard(&config, &ctx, None).await;

    assert_eq!(result.status, NodeStatus::Failure);
    let message = result.message.expect("a failure message");
    assert!(message.contains("read no light"), "{message}");
    assert_eq!(
        *ops.camera_exposure_durations.lock().unwrap(),
        vec![0.1_f64.sqrt(), 5.005]
    );
}

/// Runs the Flat Wizard against a dimmable panel that starts at brightness
/// 100 and gives `adu_per_brightness` ADU a second per unit of brightness;
/// returns the result and every brightness the panel was turned on at.
async fn flat_wizard_on_a_dimmable_panel(
    adu_per_brightness: f64,
    max_brightness: i32,
) -> (InstructionResult, Vec<i32>) {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_dimmable_flat_panel(adu_per_brightness));
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.mount_id = None;
    ctx.run.rig.filterwheel_id = None;
    ctx.run.rig.cover_calibrator_id = Some("panel-1".to_string());
    let dir = std::env::temp_dir().join(format!("sk-flat-dimmable-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).unwrap();
    ctx.run.rig.save_path = Some(dir.clone());
    let config = crate::FlatWizardConfig {
        panel_location: crate::PanelLocation::FlatPanel,
        target_adu: 30000,
        tolerance_percent: 10.0,
        min_exposure: 0.01,
        max_exposure: 1.0,
        brightness: 100,
        auto_adjust_brightness: true,
        min_brightness: 10,
        max_brightness,
        max_iterations: 40,
        flat_count: 1,
        ..Default::default()
    };

    let result = crate::flat_wizard::execute_flat_wizard(&config, &ctx, None).await;
    let _ = std::fs::remove_dir_all(&dir);
    let brightness = ops.calibrator_brightness.lock().unwrap().clone();
    (result, brightness)
}

/// A panel too dim for the target at the longest exposure is turned up 20 at
/// a time and the search starts over, until the target is reached.
#[tokio::test(start_paused = true)]
async fn a_panel_too_dim_at_the_longest_exposure_is_turned_up() {
    // 100 -> 20000 ADU at 1 s, 120 -> 24000, 140 -> 28000 (inside 30000 ± 10%).
    let (result, brightness) = flat_wizard_on_a_dimmable_panel(200.0, 255).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(brightness, vec![100, 120, 140]);
}

/// A panel too bright for the target at the shortest exposure is turned down
/// 20 at a time.
#[tokio::test(start_paused = true)]
async fn a_panel_too_bright_at_the_shortest_exposure_is_turned_down() {
    // 100 -> 50000 ADU at 0.01 s, 80 -> 40000, 60 -> 30000.
    let (result, brightness) = flat_wizard_on_a_dimmable_panel(50_000.0, 255).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(brightness, vec![100, 80, 60]);
}

/// At the panel's highest brightness the search ends at the exposure limit.
#[tokio::test(start_paused = true)]
async fn a_panel_at_its_highest_brightness_ends_at_the_exposure_limit() {
    let (result, brightness) = flat_wizard_on_a_dimmable_panel(200.0, 120).await;

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(brightness, vec![100, 120]);
    let message = result.message.expect("a failure message");
    assert!(message.contains("longest limit"), "{message}");
}
