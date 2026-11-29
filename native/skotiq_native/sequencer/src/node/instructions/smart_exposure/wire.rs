use crate::Binning;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// Configuration for the SmartExposure container instruction.
///
/// SmartExposure is the "one row per filter" automation users expect from
/// modern sequencers: instead of authoring `FilterChange → Loop(N) →
/// TakeExposure` chains by hand for L/R/G/B, the user lists one
/// [`FilterPlan`] per filter and SmartExposure handles filter changes,
/// dither cadence, and rotation order itself.
///
/// Per-filter progress is checkpointed (see [`SmartExposureCheckpoint`]) so
/// a sequence killed mid-rotation resumes on the correct filter at the
/// correct exposure count.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SmartExposureConfig {
    /// Ordered list of per-filter plans. Order is the rotation order when
    /// [`Self::rotate_filters`] is true. Editable mid-run when the sequence
    /// is paused (canEdit gating).
    pub plans: Vec<FilterPlan>,
    /// If true, take one batch from each plan in `plans` order before
    /// repeating (RGRGRG …). If false, exhaust each plan in turn before
    /// moving to the next (RRRRRGGG …). Default true (rotation).
    #[serde(default = "default_rotate_filters")]
    pub rotate_filters: bool,
    /// If true, run a dither between filter changes in addition to the
    /// per-plan `dither_every`. Default false because a filter change
    /// itself shifts the field slightly; an explicit dither is cheap
    /// insurance but not always wanted.
    #[serde(default)]
    pub dither_on_filter_change: bool,
    /// Global integration budget cap in seconds. When > 0 and the
    /// SmartExposure-local accumulated exposure time exceeds this value,
    /// SmartExposure returns `Success` even if some plans have unfilled
    /// counts. 0 = no cap (run every plan to completion).
    ///
    /// Useful for "shoot whatever fits in 4 hours" runs where the user
    /// cares about wall-clock more than per-filter completeness.
    #[serde(default)]
    pub integration_budget_secs: f64,
    /// Number of exposures to take per filter before rotating to the next
    /// filter (only meaningful when `rotate_filters` is true). Default 1 —
    /// matches the classical "one sub then rotate" behaviour. Increasing
    /// this batches multiple subs per filter visit, which reduces filter
    /// wheel wear at the cost of slightly less even temporal sampling.
    #[serde(default = "default_smart_exposure_batch_size")]
    pub batch_size: u32,
    /// "Loop until stopped" mode. When true, SmartExposure ignores the
    /// per-plan `count`s entirely and takes exactly one sub per filter,
    /// round-robin, repeating indefinitely until EITHER the
    /// `integration_budget_secs` cap is met OR the surrounding target's
    /// `end_when` window closes (or the sequence is stopped/skipped), so every
    /// filter stays evenly sampled across the whole available window.
    ///
    /// In this mode `batch_size` is forced to 1 and `rotate_filters` to true
    /// regardless of their stored values, because "1 sub per filter,
    /// round-robin" is the whole point. Default false.
    ///
    /// Entering this mode with NO integration budget AND no detectable
    /// target-window/stop bound is a misconfiguration — the executor returns
    /// Failure rather than spinning forever.
    #[serde(default)]
    pub loop_until_stopped: bool,
}

fn default_rotate_filters() -> bool {
    true
}

fn default_smart_exposure_batch_size() -> u32 {
    1
}

impl Default for SmartExposureConfig {
    fn default() -> Self {
        Self {
            plans: Vec::new(),
            rotate_filters: default_rotate_filters(),
            dither_on_filter_change: false,
            integration_budget_secs: 0.0,
            batch_size: default_smart_exposure_batch_size(),
            loop_until_stopped: false,
        }
    }
}

/// One per-filter row in a [`SmartExposureConfig`]. Conceptually equivalent
/// to a `FilterChange → Loop(count) → TakeExposure` chain, but stored as a
/// single data row so the UI can present a tabular editor.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FilterPlan {
    /// Filter wheel slot name (e.g. "L", "Ha"). Matched against the
    /// connected filter wheel's name list when `filter_index` is None.
    pub filter_name: String,
    /// 0-based filter wheel index. Preferred over `filter_name` for
    /// reliability — matches `FilterConfig::filter_index`. None falls back
    /// to name matching.
    #[serde(default)]
    pub filter_index: Option<i32>,
    /// Total number of exposures to take for this filter. Used together
    /// with the per-filter completed count in
    /// [`SmartExposureCheckpoint`] to decide when this plan is done.
    pub count: u32,
    /// Sub-exposure duration in seconds.
    pub duration_secs: f64,
    /// Optional gain override. None means "use camera/profile default".
    #[serde(default)]
    pub gain: Option<i32>,
    /// Optional offset override.
    #[serde(default)]
    pub offset: Option<i32>,
    /// Binning for this filter. Defaults to 1x1.
    #[serde(default)]
    pub binning: Binning,
    /// Dither cadence: after this plan's frame, dither when the Smart
    /// Exposure node has taken a multiple of N frames, counted across all
    /// its filters. None (or Some(0)) never dithers after this plan's
    /// frames.
    #[serde(default)]
    pub dither_every: Option<u32>,
    /// Optional DepthLock binding. When set, Smart Exposure asks the host's
    /// goal store for a verdict before each batch of this plan and treats an
    /// achieved goal as the plan being complete. `None` (the default, and
    /// every pre-feature sequence document) leaves the plan purely
    /// count-bounded.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub depth_goal: Option<crate::depth_goal::DepthGoalBinding>,
    /// Where this plan's frames are saved, as `ExposureConfig::save_to`.
    #[serde(default)]
    pub save_to: Option<String>,
}

impl Default for FilterPlan {
    fn default() -> Self {
        Self {
            filter_name: String::new(),
            filter_index: None,
            count: 10,
            duration_secs: 60.0,
            gain: None,
            offset: None,
            binning: Binning::default(),
            dither_every: None,
            depth_goal: None,
            save_to: None,
        }
    }
}

/// Per-filter progress record persisted in
/// [`crate::checkpoint::SessionCheckpoint::smart_exposure_states`], keyed
/// by node id. Checkpoints without an entry resume from a fresh state
/// (all counts zero, plan index 0).
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SmartExposureCheckpoint {
    /// completed_count keyed by filter name. We key by name (not index)
    /// because the user might re-order plans between runs; resuming on
    /// the "L" plan should still see "L" frames already taken even if it
    /// moved from index 0 to index 2.
    pub per_filter_completed: HashMap<String, u32>,
    /// Index of the plan currently being executed (so resume returns to
    /// the right row, not necessarily the first incomplete plan when
    /// `rotate_filters` is false).
    pub current_plan_index: usize,
    /// Accumulated integration seconds attributed to this SmartExposure
    /// node, used for the per-node `integration_budget_secs` cap.
    pub completed_integration_secs: f64,
    /// DepthLock goals this node has already retired, keyed by goal id with
    /// the revision the verdict was for. Recorded so a resumed run neither
    /// re-announces the completion nor re-queries a store that may have
    /// moved on; the store's own record is still the durable verdict.
    /// Absent in pre-feature checkpoints.
    #[serde(default)]
    pub depth_completed: HashMap<String, u64>,
}
