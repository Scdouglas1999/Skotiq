use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// A panel's mosaic identity, as the app numbers it: `panel_index` in capture
/// order (FITS `PANELIDX` is `panel_index + 1`, the number the operator sees),
/// `row` from the top of the grid as drawn (north at rotation 0) and `column`
/// from the left (east). The app owns the numbering; this carries it to the
/// frames.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MosaicPanelInfo {
    pub mosaic_name: String,
    pub panel_index: i32,
    pub total_panels: i32,
    pub row: i32,
    pub column: i32,
}

impl MosaicPanelInfo {
    pub fn display_label(&self) -> String {
        format!("Panel {}/{}", self.panel_index + 1, self.total_panels)
    }
}

/// Target header configuration - the root node for each target in the sequence.
/// Contains coordinates, scheduling constraints, and optional mosaic panel info.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TargetHeaderConfig {
    pub target_name: String,
    pub ra_hours: f64,
    pub dec_degrees: f64,
    pub rotation: Option<f64>,
    pub priority: i32,
    /// **Deprecated as a runtime input** — kept for serialization back-compat.
    /// Pre-sequences populate this; the runtime now translates it
    /// (via [`crate::scheduling::legacy_to_triggers`]) into a
    /// `TargetTrigger::AltitudeAbove` term inside the effective `start_when`.
    /// New sequences should leave this `None` and set `start_when` directly.
    pub min_altitude: Option<f64>,
    /// **Deprecated as a runtime input** — kept for serialization back-compat.
    /// Translated into a `TargetTrigger::AltitudeAbove(N)` term inside
    /// `end_when` at load time.
    pub max_altitude: Option<f64>,
    /// **Deprecated** — Time constraint: don't start imaging before this
    /// Unix timestamp. Kept for back-compat; translated into a
    /// `TargetTrigger::TimeAfter` inside `start_when` when no explicit
    /// `start_when` is present.
    #[serde(default)]
    pub start_after: Option<i64>,
    /// **Deprecated** — Time constraint: stop imaging by this Unix
    /// timestamp. Translated into a `TargetTrigger::TimeAfter` inside
    /// `end_when` when no explicit `end_when` is present.
    #[serde(default)]
    pub end_before: Option<i64>,
    /// Mosaic panel info if this target is part of a mosaic
    #[serde(default)]
    pub mosaic_panel: Option<MosaicPanelInfo>,
    // per-target altitude crossings (SGP-style).
    //
    // `start_when` is a wait condition: TargetHeader doesn't begin executing
    // children until it becomes true. If already true at sequence start, no
    // wait. `end_when` is a stop condition: as soon as it becomes true,
    // remaining children are Skipped and the target returns Success.
    //
    // Both are optional and serialise with `#[serde(default)]`: a sequence
    // that does not carry them has neither condition.
    //
    // When BOTH the new fields and the legacy `min_altitude`/`start_after`
    // / `max_altitude`/`end_before` fields are present, the explicit
    // `start_when`/`end_when` wins. When only the legacy fields are
    // present, [`Self::effective_start_when`]/[`Self::effective_end_when`]
    // synthesise an equivalent trigger via
    // [`crate::scheduling::legacy_to_triggers`].
    /// wait condition: target only starts once this becomes true.
    #[serde(default)]
    pub start_when: Option<crate::scheduling::TargetTrigger>,
    /// stop condition: target ends as soon as this becomes true.
    #[serde(default)]
    pub end_when: Option<crate::scheduling::TargetTrigger>,
    /// how often (seconds) the runtime re-evaluates `start_when`
    /// and `end_when` while imaging. Default 30s. Setting this very low
    /// will burn CPU; setting it very high will delay reacting to the
    /// crossing.
    #[serde(default = "default_trigger_poll_interval_secs")]
    pub trigger_poll_interval_secs: u32,
    // Per-target integration budget.
    // `scheduling::integration_budget`. `#[serde(default)]` keeps backward
    // compatibility with previously-saved sequences that lack the field.
    //
    // The Smart Exposure and Target Scheduler
    // nodes both read this struct via `TargetHeaderConfig::integration_budget()`
    // and consult the per-run `BudgetState` cache that `target_header.rs`
    // installs on the ExecutionContext.
    #[serde(default)]
    pub integration_budget: Option<IntegrationBudget>,

    // adaptive sky-conditions target swap.
    //
    // Brightness tier hint consulted by the TargetScheduler's adaptive-swap
    // logic when live conditions drop. `None` => the scheduler infers from
    // object type / magnitude (currently treated as `Medium`); `Some(tier)`
    // pins the target to the user's choice. `#[serde(default)]` keeps the
    // field absent from existing JSON checkpoints (back-compat).
    #[serde(default)]
    pub brightness_tier_hint: Option<crate::scheduling::BrightnessTier>,
}

fn default_trigger_poll_interval_secs() -> u32 {
    30
}

impl Default for TargetHeaderConfig {
    fn default() -> Self {
        Self {
            target_name: String::new(),
            ra_hours: 0.0,
            dec_degrees: 0.0,
            rotation: None,
            priority: 0,
            min_altitude: None,
            max_altitude: None,
            start_after: None,
            end_before: None,
            mosaic_panel: None,
            start_when: None,
            end_when: None,
            trigger_poll_interval_secs: default_trigger_poll_interval_secs(),
            integration_budget: None,
            brightness_tier_hint: None,
        }
    }
}

/// Per-target integration budget.
///
/// Users can specify either:
/// * an absolute total wall-clock integration cap (`total_secs > 0`), OR
/// * a per-filter breakdown (`per_filter`) — each entry is either an
///   [`FilterBudgetEntry::Absolute`] cap in seconds, or a [`FilterBudgetEntry::Ratio`]
///   that is normalised against the other ratios in the same target to
///   carve up `total_secs`.
///
/// Both can be combined: "8h LRGB at 4:1:1:1" sets `total_secs = 28_800`
/// and four ratio entries. The runtime computes the per-filter absolute
/// cap from the ratio at first use.
///
/// When the budget is hit the [`crate::node::logic::target_header`] runtime
/// marks the target Success (not Failure) and execution proceeds to the next
/// sibling. See also
/// [`LoopCondition::IntegrationTime`](crate::LoopCondition::IntegrationTime):
/// when both are set on the same subtree the BUDGET wins (it's the more
/// specific constraint).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct IntegrationBudget {
    /// Total wall-clock integration cap across all filters (seconds).
    /// `0.0` means "no overall cap"; only `per_filter` entries apply.
    #[serde(default)]
    pub total_secs: f64,
    /// Per-filter budgets. Filter name -> entry. Empty map means
    /// "only `total_secs` applies" (no per-filter caps).
    #[serde(default)]
    pub per_filter: HashMap<String, FilterBudgetEntry>,
    /// When the budget is hit, the TargetHeader returns Success and the
    /// executor advances to the next sibling. Default true. When false,
    /// the budget is purely informational (UI surfaces progress but
    /// does not gate execution).
    #[serde(default = "default_stop_on_budget_met")]
    pub stop_on_budget_met: bool,
}

fn default_stop_on_budget_met() -> bool {
    true
}

impl Default for IntegrationBudget {
    fn default() -> Self {
        Self {
            total_secs: 0.0,
            per_filter: HashMap::new(),
            stop_on_budget_met: default_stop_on_budget_met(),
        }
    }
}

/// One entry in [`IntegrationBudget::per_filter`].
///
/// `#[serde(tag = "kind", content = "value")]` keeps the JSON shape
/// `{"kind":"Absolute","value":3600.0}` / `{"kind":"Ratio","value":4.0}` so
/// the Dart side can round-trip without a custom deserializer.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(tag = "kind", content = "value")]
pub enum FilterBudgetEntry {
    /// Absolute time in this filter (seconds).
    Absolute(f64),
    /// Ratio relative to other filters in the same target. Normalised at
    /// runtime: each ratio gets `(ratio / sum_of_ratios) * total_secs`.
    Ratio(f64),
    /// Count-based completion: "N accepted frames of `sub_secs` each" — the
    /// NINA Target Scheduler model ("60 x Ha 300s until N accepted"). The
    /// budget registry credits ACCEPTED-frame exposure time only (rejected
    /// subs are subtracted upstream in the expose instruction), so the
    /// equivalent integration cap is `desired_accepted * sub_secs`: once the
    /// accumulated accepted-seconds for the filter reach that product, the
    /// filter has its N accepted subs. Resolving Count to a time cap lets the
    /// existing time-based [`crate::scheduling::BudgetState::is_met`] machinery
    /// enforce count completion without a parallel counter, and the
    /// per-filter accepted-seconds persist across pause/resume and (via the
    /// session-handoff carry-over seeding) across nights.
    Count {
        /// Number of ACCEPTED subs required for this filter.
        desired_accepted: u32,
        /// Per-sub exposure length (seconds). Must equal the exposure
        /// node's `duration_secs` for this filter so the seconds→count
        /// mapping is exact.
        sub_secs: f64,
    },
}

impl IntegrationBudget {
    /// Resolve the absolute per-filter cap (seconds) for a single filter
    /// given the budget's totals and ratio entries. Returns `None` when
    /// the filter has no entry AND no overall total applies to it. This
    /// is the single source of truth — both the runtime and the
    /// dry-run preview UI must read from here.
    pub fn resolved_filter_cap(&self, filter: &str) -> Option<f64> {
        match self.per_filter.get(filter) {
            Some(FilterBudgetEntry::Absolute(secs)) if *secs > 0.0 => Some(*secs),
            // Count → equivalent accepted-integration time cap. Requires a
            // positive frame count AND a positive per-sub length; either at
            // zero means "no cap" (fail closed — the validator surfaces a
            // misconfigured Count entry).
            Some(FilterBudgetEntry::Count {
                desired_accepted,
                sub_secs,
            }) if *desired_accepted > 0 && *sub_secs > 0.0 => {
                Some(f64::from(*desired_accepted) * *sub_secs)
            }
            Some(FilterBudgetEntry::Ratio(r)) if *r > 0.0 => {
                let total = self.total_secs;
                if total <= 0.0 {
                    // Ratio entries without a total can't be turned into
                    // absolute caps. The validator rules surface this as
                    // an error; here we fail closed.
                    None
                } else {
                    let sum: f64 = self
                        .per_filter
                        .values()
                        .filter_map(|e| match e {
                            FilterBudgetEntry::Ratio(r) if *r > 0.0 => Some(*r),
                            _ => None,
                        })
                        .sum();
                    if sum <= 0.0 {
                        None
                    } else {
                        Some((*r / sum) * total)
                    }
                }
            }
            // `Absolute(0.0)`, `Ratio(0.0)`, `Count` with a zero count or
            // zero sub length, missing entry: no cap.
            _ => None,
        }
    }

    /// Resolved absolute caps for every filter mentioned in `per_filter`,
    /// keyed by filter name. Filters with `None` cap are omitted.
    pub fn resolved_caps(&self) -> HashMap<String, f64> {
        self.per_filter
            .keys()
            .filter_map(|f| self.resolved_filter_cap(f).map(|cap| (f.clone(), cap)))
            .collect()
    }

    /// True iff the budget is meaningful (at least one cap that can ever
    /// fire). Used by [`TargetHeaderConfig::integration_budget`] to
    /// suppress no-op budget UI/runtime work.
    pub fn is_active(&self) -> bool {
        self.total_secs > 0.0
            || self.per_filter.values().any(|e| match e {
                FilterBudgetEntry::Absolute(s) => *s > 0.0,
                FilterBudgetEntry::Ratio(r) => *r > 0.0,
                FilterBudgetEntry::Count {
                    desired_accepted,
                    sub_secs,
                } => *desired_accepted > 0 && *sub_secs > 0.0,
            })
    }
}

impl TargetHeaderConfig {
    /// Check if this target has time constraints
    pub fn has_time_constraints(&self) -> bool {
        self.start_after.is_some() || self.end_before.is_some()
    }

    /// Check if this target has altitude constraints
    pub fn has_altitude_constraints(&self) -> bool {
        self.min_altitude.is_some() || self.max_altitude.is_some()
    }

    /// Get display name including mosaic panel info if applicable
    pub fn display_name(&self) -> String {
        if let Some(ref panel) = self.mosaic_panel {
            format!("{} ({})", self.target_name, panel.display_label())
        } else {
            self.target_name.clone()
        }
    }

    /// explicit accessor so Smart Exposure
    /// and Target Scheduler can read the budget without
    /// coupling to the field layout. Returns `None` when no budget is
    /// configured or when the budget is structurally inactive
    /// (every cap is zero).
    pub fn integration_budget(&self) -> Option<&IntegrationBudget> {
        self.integration_budget.as_ref().filter(|b| b.is_active())
    }

    /// effective start-when trigger for this target.
    ///
    /// Returns:
    /// * `Some(start_when)` if the user explicitly set one — the explicit
    ///   field wins over any legacy fields.
    /// * Otherwise, synthesises a trigger from the legacy
    ///   `start_after` / `min_altitude` fields via
    ///   [`crate::scheduling::legacy_to_triggers`].
    /// * `None` when both the explicit and legacy slots are empty —
    ///   "no start gate".
    pub fn effective_start_when(&self) -> Option<crate::scheduling::TargetTrigger> {
        if self.start_when.is_some() {
            return self.start_when.clone();
        }
        crate::scheduling::legacy_to_triggers(
            self.start_after,
            self.end_before,
            self.min_altitude,
            self.max_altitude,
        )
        .0
    }

    /// effective end-when trigger. Same precedence as
    /// [`Self::effective_start_when`].
    pub fn effective_end_when(&self) -> Option<crate::scheduling::TargetTrigger> {
        if self.end_when.is_some() {
            return self.end_when.clone();
        }
        crate::scheduling::legacy_to_triggers(
            self.start_after,
            self.end_before,
            self.min_altitude,
            self.max_altitude,
        )
        .1
    }

    /// poll interval (seconds) honouring zero / pathological
    /// inputs by clamping to at least 1s.
    pub fn effective_poll_interval_secs(&self) -> u32 {
        self.trigger_poll_interval_secs.max(1)
    }
}

/// Legacy type alias for backward compatibility
pub type TargetGroupConfig = TargetHeaderConfig;
