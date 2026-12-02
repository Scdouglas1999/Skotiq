//! The flat-exposure search the sequencer's Flat Wizard step runs, for the
//! flat-wizard screen.

use skotiq_sequencer::flat_wizard::search;

/// The first test exposure for a search between `min_secs` and `max_secs`.
#[flutter_rust_bridge::frb(sync)]
pub fn api_flat_first_exposure(min_secs: f64, max_secs: f64) -> f64 {
    search::first_exposure(min_secs, max_secs)
}

/// The next test exposure after `current_secs` measured `adu` against
/// `target_adu`, kept inside `min_secs..=max_secs`.
#[flutter_rust_bridge::frb(sync)]
pub fn api_flat_next_exposure(
    current_secs: f64,
    adu: f64,
    target_adu: f64,
    min_secs: f64,
    max_secs: f64,
) -> f64 {
    search::next_exposure(current_secs, adu, target_adu, min_secs, max_secs)
}

/// Whether `next_secs` is no change from `current_secs`: the search is at a
/// limit of its range.
#[flutter_rust_bridge::frb(sync)]
pub fn api_flat_exposure_cannot_change(current_secs: f64, next_secs: f64) -> bool {
    search::cannot_change(current_secs, next_secs)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture() -> serde_json::Value {
        skotiq_wire_fixtures::fixture_json("flat_exposure_search.json")
    }

    #[test]
    fn the_entries_take_the_pinned_steps() {
        let fixture = fixture();
        for case in fixture["start"].as_array().unwrap() {
            let n = |key: &str| case[key].as_f64().unwrap();
            assert_eq!(
                api_flat_first_exposure(n("min"), n("max")),
                n("start"),
                "{case}"
            );
        }
        for case in fixture["steps"].as_array().unwrap() {
            let n = |key: &str| case[key].as_f64().unwrap();
            let next =
                api_flat_next_exposure(n("current"), n("adu"), n("target"), n("min"), n("max"));
            assert!((next - n("next")).abs() <= 1e-12, "{case}: {next}");
        }
    }

    #[test]
    fn a_step_at_a_limit_is_no_change() {
        assert!(api_flat_exposure_cannot_change(30.0, 30.0));
        assert!(!api_flat_exposure_cannot_change(0.001, 0.0015));
    }
}
