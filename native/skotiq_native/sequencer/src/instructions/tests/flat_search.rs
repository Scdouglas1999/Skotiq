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
