//! Per-run trigger preparation: clear the previous run's latches, disarm the
//! triggers this run's hardware cannot act on, carry the settings onto the
//! reset trigger state, arm temperature compensation, and read
//! the sequence's own autofocus tuning and Center sync choice.

use super::*;

impl SequenceExecutor {
    pub(super) async fn prepare_run_triggers(&mut self) {
        // Per-run trigger hygiene. `TriggerManager` (and its `TriggerState`) are
        // built once in `SequenceExecutor::new()` and live for the whole process,
        // so without this every latch set by run N (such as
        // `autofocus_invalidated`) is still set when run N+1 starts.
        //
        // Then disarm the standard autofocus-action triggers when this run has
        // no focuser. A filter or target change invalidates the autofocus state,
        // which makes the HFR trigger fire unconditionally on the next tick;
        // with no focuser the executor's Autofocus arm cannot act, and the run
        // would wait at the boundary indefinitely.
        {
            let mut manager = self.shared.trigger_manager.write().await;
            if !self.resume_prepared {
                // A run that is not the resume `resume_from_checkpoint`
                // prepared is a fresh start, whatever the trigger state was
                // restored from earlier in this launch.
                manager.state().write().await.restored_from_checkpoint = false;
            }
            manager.reset_for_new_run().await;
            self.shared.settings.project_at_start(&mut manager).await;
            let compensation = match self.sequence.as_ref() {
                Some(plan) if crate::temperature_compensation::plan_compensates(plan) => {
                    tracing::info!(
                        "The plan has its own Temperature Compensation steps; the run does not \
                         also compensate between frames"
                    );
                    None
                }
                plan => {
                    let carried = plan.and_then(
                        crate::temperature_compensation::FocusCompensationSettings::carried_by,
                    );
                    if let Some(settings) =
                        self.shared.settings.compensation_between_frames(carried)
                    {
                        tracing::info!(
                            "Temperature compensation between frames: {} steps/°C, moves of at \
                             least {} steps",
                            settings.steps_per_degree,
                            settings.min_steps
                        );
                    }
                    Some(crate::temperature_compensation::FocusCompensation::carrying(carried))
                }
            };
            manager.state().write().await.focus.between_frames = compensation;
        }
        if self.devices().focuser_id.is_none() {
            let disarmed = {
                let mut manager = self.shared.trigger_manager.write().await;
                manager.disarm_autofocus_triggers()
            };
            if !disarmed.is_empty() {
                tracing::warn!(
                    "No focuser is configured for this run; disarming autofocus-action \
                 triggers [{}]. Focus drift will NOT be corrected automatically — \
                 connect a focuser to re-enable trigger-driven refocus.",
                    disarmed.join(", ")
                );
            }
        }

        // The sequence's own autofocus tuning, for trigger-fired refocus when
        // the operator's settings were never pushed.
        let node_af = self
            .root_node
            .as_ref()
            .and_then(|root| find_first_autofocus_config(&**root));
        if self.shared.settings.read().autofocus.is_none() {
            match &node_af {
                Some(node_af) => tracing::info!(
                    "Trigger-fired refocus uses the sequence's Autofocus node tuning \
                     (method={:?}, step_size={}, steps_out={}, exposure={}s, backlash={})",
                    node_af.method,
                    node_af.step_size,
                    node_af.steps_out,
                    node_af.exposure_duration,
                    node_af.backlash_compensation,
                ),
                None => tracing::warn!(
                    "No Autofocus node in the sequence to seed trigger-autofocus tuning; \
                     trigger-fired refocus will use library defaults. Add an Autofocus \
                     instruction (or push a profile AF config) so triggers use your real \
                     step size / exposure / backlash."
                ),
            }
        }
        self.shared.settings.set_sequence_autofocus(node_af);
        // The run's own recenters correct as the plan's Center steps do.
        self.shared.settings.set_sequence_center_sync(
            self.root_node
                .as_ref()
                .and_then(|root| first_center_sync(&**root)),
        );

        // surface trigger-creation-time clamp diagnostics
        // (e.g. FocusDrift.window_size > FOCUS_DRIFT_WINDOW_MAX) as
        // user-visible errors on the run dashboard. The clamping itself
        // happens silently inside `Trigger::new` during standard-trigger
        // seeding and sequence load; emitting once per Start is enough for
        // the user to see and fix the configuration.
        {
            let mgr = self.shared.trigger_manager.read().await;
            for trigger in mgr.triggers() {
                if let Some(warning) = &trigger.clamp_warning {
                    let msg = format!(
                        "Trigger '{}' ({}) clamped: {} was {}; clamped to maximum {}. \
                     Reduce {} in the trigger configuration to silence this warning.",
                        trigger.name,
                        trigger.id,
                        warning.field,
                        warning.original,
                        warning.clamped_to,
                        warning.field,
                    );
                    // A clamp is an advisory about configuration, not a run
                    // failure: the trigger is armed, just at the maximum
                    // instead of the number that was typed. It rode
                    // `ExecutorEvent::Error` only because no warning channel
                    // existed, which filed it under a red "Errors" heading in
                    // the Session Report of runs that completed.
                    self.shared
                        .run_state
                        .emit(ExecutorEvent::Warning { message: msg });
                }
            }
        }
    }
}
