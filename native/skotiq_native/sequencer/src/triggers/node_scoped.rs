//! Triggers a Take Exposures step declares for its own frames: judged after
//! each frame of its burst, so an action follows the frame that crossed the
//! limit. The step dispatches the action; this owns the condition and the
//! trigger's latches.

use super::TriggerState;
use crate::{ExposureTrigger, TriggerAction, TriggerCondition};
use chrono::{DateTime, Utc};
use std::collections::{HashMap, HashSet};

/// The id of the trigger at `index` in node `node_id`'s list.
pub fn node_trigger_id(node_id: &str, index: usize) -> String {
    format!("{node_id}#{index}")
}

/// What node-scoped triggers latched this run, by trigger id.
#[derive(Debug, Clone, Default)]
pub struct NodeTriggerLatches {
    /// Triggers whose condition held on their last evaluation. A `Notify`
    /// trigger tells the operator when its id is added and stays quiet while
    /// it is present, so a soft hour is one notification rather than one per
    /// burst.
    holding: HashSet<String>,
    /// When each trigger last acted, for its debounce.
    last_acted: HashMap<String, DateTime<Utc>>,
}

impl NodeTriggerLatches {
    /// Whether the trigger `id` acts on this evaluation, where its condition
    /// `holds` or not. After it acts it stays quiet for its `debounce_secs`,
    /// whatever the condition does meanwhile.
    fn acts(
        &mut self,
        id: &str,
        trigger: &ExposureTrigger,
        holds: bool,
        now: DateTime<Utc>,
    ) -> bool {
        if !holds {
            self.holding.remove(id);
            return false;
        }
        let new_episode = self.holding.insert(id.to_string());
        let quiet = trigger.debounce_secs > 0.0
            && self.last_acted.get(id).is_some_and(|at| {
                (now - *at).num_milliseconds() < (trigger.debounce_secs * 1000.0) as i64
            });
        let notify_again = !new_episode && matches!(trigger.action, TriggerAction::Notify);
        if quiet || notify_again {
            return false;
        }
        self.last_acted.insert(id.to_string(), now);
        true
    }
}

impl TriggerState {
    /// The guiding RMS a node-scoped trigger judges, in arcseconds (the unit
    /// its limit is typed in): the latest sample at the guider's pixel scale.
    /// None while the run images unguided after the guide-star recovery ran
    /// out, or when the guider reports no pixel scale.
    pub fn node_trigger_guiding_rms_arcsec(&self) -> Option<f64> {
        let scale = self.latches.guide_pixel_scale?;
        self.latches
            .guiding_rms_history
            .as_ref()
            .filter(|_| !self.guiding.is_unguided())
            .and_then(|history| history.last())
            .map(|(_, rms)| rms * scale)
    }

    /// Judge the node-scoped trigger `id` after a frame measured `frame_hfr`,
    /// and whether it acts now.
    pub fn judge_node_trigger(
        &mut self,
        id: &str,
        trigger: &ExposureTrigger,
        frame_hfr: Option<f64>,
        guiding_rms: Option<f64>,
        now: DateTime<Utc>,
    ) -> bool {
        let holds = self.node_trigger_condition_holds(&trigger.condition, frame_hfr, guiding_rms);
        self.latches.node_triggers.acts(id, trigger, holds, now)
    }

    fn node_trigger_condition_holds(
        &self,
        condition: &TriggerCondition,
        frame_hfr: Option<f64>,
        guiding_rms: Option<f64>,
    ) -> bool {
        match condition {
            TriggerCondition::HfrAbove(threshold) => frame_hfr.is_some_and(|hfr| hfr > *threshold),
            TriggerCondition::GuidingRmsAbove(threshold) => {
                guiding_rms.is_some_and(|rms| rms > *threshold)
            }
            TriggerCondition::DriftAbove { ra_px, dec_px } => match self.calculate_drift_pixels() {
                Some((drift_ra_px, drift_dec_px)) => {
                    let drift_exceeds = drift_ra_px > *ra_px || drift_dec_px > *dec_px;
                    if drift_exceeds {
                        tracing::warn!(
                            "Drift detected: RA={:.2}px (threshold={:.2}px), Dec={:.2}px (threshold={:.2}px)",
                            drift_ra_px,
                            ra_px,
                            drift_dec_px,
                            dec_px
                        );
                    }
                    drift_exceeds
                }
                None => {
                    tracing::debug!(
                        "Drift trigger check skipped - insufficient plate solve data (thresholds: ra_px={}, dec_px={})",
                        ra_px,
                        dec_px
                    );
                    false
                }
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn trigger(action: TriggerAction, debounce_secs: f64) -> ExposureTrigger {
        ExposureTrigger {
            condition: TriggerCondition::HfrAbove(3.0),
            action,
            debounce_secs,
        }
    }

    #[test]
    fn a_notify_trigger_acts_once_per_episode() {
        let mut state = TriggerState::new();
        let notify = trigger(TriggerAction::Notify, 0.0);
        let now = Utc::now();
        let id = node_trigger_id("lights", 0);
        assert!(state.judge_node_trigger(&id, &notify, Some(4.0), None, now));
        assert!(!state.judge_node_trigger(&id, &notify, Some(4.0), None, now));
        assert!(!state.judge_node_trigger(&id, &notify, Some(2.0), None, now));
        assert!(state.judge_node_trigger(&id, &notify, Some(4.0), None, now));
    }

    #[test]
    fn a_trigger_stays_quiet_for_its_debounce_after_it_acts() {
        let mut state = TriggerState::new();
        let pause = trigger(TriggerAction::PauseAndRecalibrate, 60.0);
        let id = node_trigger_id("lights", 1);
        let start = Utc::now();
        assert!(state.judge_node_trigger(&id, &pause, Some(4.0), None, start));
        let soon = start + chrono::Duration::seconds(30);
        assert!(!state.judge_node_trigger(&id, &pause, Some(4.0), None, soon));
        let later = start + chrono::Duration::seconds(61);
        assert!(state.judge_node_trigger(&id, &pause, Some(4.0), None, later));
    }

    /// A guiding RMS trigger's limit is typed in arcseconds; the run's
    /// guiding samples are pixels at the guider's pixel scale.
    #[test]
    fn a_guiding_rms_trigger_judges_arcseconds() {
        let mut state = TriggerState::new();
        let rms_trigger = ExposureTrigger {
            condition: TriggerCondition::GuidingRmsAbove(2.0),
            action: TriggerAction::Notify,
            debounce_secs: 0.0,
        };
        let id = node_trigger_id("lights", 2);
        let now = Utc::now();
        state.update_guiding_rms(1.0, Some(2.5));
        assert_eq!(state.node_trigger_guiding_rms_arcsec(), Some(2.5));
        let rms = state.node_trigger_guiding_rms_arcsec();
        assert!(state.judge_node_trigger(&id, &rms_trigger, None, rms, now));

        state.update_guiding_rms(1.0, None);
        assert_eq!(state.node_trigger_guiding_rms_arcsec(), None);
    }

    #[test]
    fn a_new_run_forgets_what_node_triggers_latched() {
        let mut state = TriggerState::new();
        let notify = trigger(TriggerAction::Notify, 0.0);
        let id = node_trigger_id("lights", 0);
        let now = Utc::now();
        assert!(state.judge_node_trigger(&id, &notify, Some(4.0), None, now));
        state.reset_for_new_run();
        assert!(state.judge_node_trigger(&id, &notify, Some(4.0), None, now));
    }
}
