//! The run's focus compensation for temperature.

use super::part::state_part;
use crate::temperature_compensation::FocusCompensation;

state_part! {
    /// What the run's one focus compensator holds: the plan's Temperature
    /// Compensation steps, or, in a plan without them, the compensation
    /// between light frames the operator turned on. Kept apart from the
    /// autofocus triggers' latches. Reset at the start of every run, with
    /// the latches.
    pub struct FocusCompensationState, checkpointed as FocusCompensationSnapshot {
        persisted {
            /// The temperature a Temperature Compensation step measures from:
            /// the focuser's first reading of the run, the reading at the
            /// last autofocus, or the step's own last move.
            pub compensation_baseline_temperature: Option<f64>,
            /// Where an absolute-mode Temperature Compensation step measures
            /// its moves from.
            pub baseline_focuser_position: Option<i32>,
        }
        transient {
            /// The compensation between light frames, in a plan without
            /// steps of its own; it compensates while the operator's
            /// setting is on. Its reference is the run's own: a new run
            /// measures from its first light frame.
            pub between_frames: Option<FocusCompensation>,
        }
    }
}

impl FocusCompensationState {
    /// The focuser read `temperature`; the first reading of a run is where
    /// the steps measure from.
    pub fn temperature_read(&mut self, temperature: f64) {
        self.compensation_baseline_temperature
            .get_or_insert(temperature);
    }

    /// An autofocus found the focus to hold at `temperature`: compensation
    /// measures from it, even one that landed where the focuser already was.
    pub fn autofocus_found_focus(&mut self, temperature: Option<f64>) {
        self.compensation_baseline_temperature = temperature;
        self.baseline_focuser_position = None;
        if let Some(compensation) = self.between_frames.as_mut() {
            compensation.forget_reference();
        }
    }

    /// An autofocus ran at `temperature` and did not converge. The steps
    /// measure from here, as after a found focus; the compensation between
    /// frames goes on holding the focus the sweep returned to.
    pub fn autofocus_attempted(&mut self, temperature: Option<f64>) {
        self.compensation_baseline_temperature = temperature;
    }

    /// A filter's focus offset moved the focuser `steps`; see
    /// [`FocusCompensation::shifted_by`].
    pub fn filter_offset_moved(&mut self, steps: i32) {
        if let Some(compensation) = self.between_frames.as_mut() {
            compensation.shifted_by(steps);
        }
    }
}
