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
            /// Where an absolute-mode Temperature Compensation step measures
            /// its moves from.
            pub baseline_focuser_position: Option<i32>,
        }
        transient {
            /// The compensation between light frames, when the operator
            /// turned it on. Its reference is the run's own: a new run
            /// measures from its first light frame.
            pub between_frames: Option<FocusCompensation>,
        }
    }
}

impl FocusCompensationState {
    /// An autofocus found the focus to hold: compensation measures from it,
    /// even one that landed where the focuser already was. A sweep that did
    /// not converge returns to the focus it started from, which compensation
    /// goes on holding, so it does not call this.
    pub fn autofocus_found_focus(&mut self) {
        if let Some(compensation) = self.between_frames.as_mut() {
            compensation.forget_reference();
        }
    }

    /// A filter's focus offset moved the focuser `steps`; see
    /// [`FocusCompensation::shifted_by`].
    pub fn filter_offset_moved(&mut self, steps: i32) {
        if let Some(compensation) = self.between_frames.as_mut() {
            compensation.shifted_by(steps);
        }
    }
}
