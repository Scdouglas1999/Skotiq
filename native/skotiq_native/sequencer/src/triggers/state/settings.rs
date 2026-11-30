//! Operator settings the trigger monitor and the instructions read.

use super::part::state_part;
use super::TriggerState;
use std::sync::Arc;
use tokio::sync::RwLock;

/// The run's observing site, the safety fail mode for the recovery's weather
/// check, and the guider settle of the standard flip trigger. The operator's
/// other settings are read from [`TriggerState::run_config`]. Never reset by a
/// run.
#[derive(Debug, Clone, Default)]
pub struct TriggerSettings {
    /// The run's observing site, as the trigger monitor last read it
    /// from the host's store ([`crate::executor::RunSite`]).
    pub observer_latitude: Option<f64>,
    pub observer_longitude: Option<f64>,
    /// The operator's guider settle settings (carried on the meridian-flip
    /// config), when known.
    pub guiding_settle: Option<crate::GuiderSettle>,
    /// The run's safety fail mode, copied from the run's settings, so the
    /// weather hold resolves a missing safety reading the same way the
    /// monitor does.
    pub safety_fail_mode: crate::SafetyFailMode,
}

state_part! {
    /// Values copied from the armed triggers' configuration on every
    /// evaluation tick (`TriggerManager::sync_state_from_config`), so the
    /// instructions and the trigger evaluator can read them from the state.
    pub struct MirroredTriggerConfig, checkpointed as TriggerConfigSnapshot {
        persisted {
            /// The active meridian trigger method (so MountTrackingLost can defer to OnTrackingLimitHit)
            pub meridian_trigger_method: Option<crate::MeridianTriggerMethod>,
        }
        transient {
            /// The hour angle, in minutes past the meridian, at which the active
            /// flip trigger's flip is due ([`crate::triggers::flip_due`]),
            /// propagated by [`TriggerManager::sync_state_from_config`] on every
            /// evaluation tick for the pre-frame gate and the pre-meridian hold.
            /// None when no flip trigger is enabled or its method is limit-based
            /// (not predictable in advance).
            pub meridian_flip_minutes_past: Option<f64>,
            /// Minutes before the meridian the active flip trigger stops tracking
            /// and holds the run until the flip, propagated like
            /// [`Self::meridian_flip_minutes_past`]. None when the hold is off.
            pub meridian_pause_before_minutes: Option<f64>,
            /// configurable retention window (seconds) for
            /// `guiding_rms_history`. Set by the trigger evaluator from the
            /// `GuidingFailed` trigger configuration so a user-tuned value is
            /// honoured. Defaults to 300s (5 minutes), matching the previous
            /// hardcoded behaviour.
            pub guiding_rms_retention_secs: u64 = 300,
        }
    }
}

impl TriggerState {
    /// Whether the operator asked for quality problems to stop the run. Off
    /// by default (owner decision 2026-10-06): a judgment the software makes
    /// about the frames, the guiding or the pointing notifies and the run
    /// keeps imaging; only a risk to the hardware stops a run by itself.
    pub fn stops_on_quality_problems(&self) -> bool {
        self.run_config.read().stop_on_quality_problems
    }
}

/// [`TriggerState::stops_on_quality_problems`] through the shared handle. Off
/// with no run state at all (a one-shot instruction).
pub async fn stops_on_quality_problems(state: Option<&Arc<RwLock<TriggerState>>>) -> bool {
    match state {
        Some(state) => state.read().await.stops_on_quality_problems(),
        None => false,
    }
}
