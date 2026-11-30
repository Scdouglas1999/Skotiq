//! Where a run stands: the target it images, the filter in the wheel, the
//! binning and the cooler's set-point.

use super::*;

/// The target a TargetHeader scopes its children to. Empty outside a target.
#[derive(Debug, Clone, Default)]
pub struct TargetScope {
    /// The target's stable id, the join key of its database row.
    pub target_id: Option<String>,
    pub target_name: Option<String>,
    /// Hours.
    pub target_ra: Option<f64>,
    /// Degrees.
    pub target_dec: Option<f64>,
    /// The rotator angle (degrees) the target is imaged at. `None` means
    /// centering must not move the rotator.
    pub target_rotation: Option<f64>,
    pub mosaic_panel: Option<MosaicPanelInfo>,
    /// The light filters the target's exposures use, first use first. A
    /// capture that finds the wheel on the dark slot moves to the first of
    /// these.
    pub target_light_filters: Vec<PlannedLightFilter>,
}

/// Where the run stands. Both contexts carry one and read its fields as
/// their own (`ctx.target_ra` is `ctx.cursor.target.target_ra`); a step
/// starts with a copy of the node tree's cursor and hands back what it moved
/// as a [`CursorMove`].
#[derive(Debug, Clone, Default)]
pub struct RunCursor {
    pub target: TargetScope,
    pub current_filter: Option<String>,
    /// 1-based wheel slot (`FILTPOS`).
    pub current_filter_index: Option<i32>,
    pub current_binning: Binning,
    /// Cooler set point, °C.
    pub set_temp_c: Option<f64>,
    /// When the cooler's time to bring the sensor to `set_temp_c` runs out;
    /// `None` when no cool step of this run gave it one.
    pub set_point_settle_by: Option<tokio::time::Instant>,
}

impl std::ops::Deref for RunCursor {
    type Target = TargetScope;

    fn deref(&self) -> &TargetScope {
        &self.target
    }
}

impl std::ops::DerefMut for RunCursor {
    fn deref_mut(&mut self) -> &mut TargetScope {
        &mut self.target
    }
}

/// What a step moved: the one way the run's cursor changes outside a
/// TargetHeader.
#[derive(Debug, Clone, PartialEq)]
pub enum CursorMove {
    /// A Change Filter step put the wheel on `name`. The run's triggers see
    /// a filter change.
    FilterChanged { name: String, index: Option<i32> },
    /// A burst's frames are taken through this filter, moved to or found in
    /// the wheel.
    BurstFilter {
        name: Option<String>,
        index: Option<i32>,
    },
    /// The cooler holds `set_temp_c` (`None`: off), given until `settle_by`
    /// to reach it.
    SetPoint {
        set_temp_c: Option<f64>,
        settle_by: Option<tokio::time::Instant>,
    },
}

impl RunCursor {
    /// A cursor on a target and filter for work the node tree does not run
    /// (a trigger's action, a flip's refocus): no target id or rotation.
    pub fn aimed_at(
        target_name: Option<String>,
        target_ra: Option<f64>,
        target_dec: Option<f64>,
        current_filter: Option<String>,
    ) -> Self {
        Self {
            target: TargetScope {
                target_name,
                target_ra,
                target_dec,
                ..TargetScope::default()
            },
            current_filter,
            ..Self::default()
        }
    }

    /// Take `change` into this cursor.
    pub fn apply(&mut self, change: &CursorMove) {
        match change {
            CursorMove::FilterChanged { name, index } => {
                self.current_filter = Some(name.clone());
                self.current_filter_index = *index;
            }
            CursorMove::BurstFilter { name, index } => {
                self.current_filter = name.clone();
                self.current_filter_index = *index;
            }
            CursorMove::SetPoint {
                set_temp_c,
                settle_by,
            } => {
                self.set_temp_c = *set_temp_c;
                self.set_point_settle_by = *settle_by;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn on_a_mosaic_panel() -> InstructionContext {
        let mut ctx = crate::node::context::ExecutionContext::new_for_test("panel".to_string())
            .to_instruction_context("panel")
            .await;
        ctx.target = TargetScope {
            target_id: Some("m31-p2".to_string()),
            target_name: Some("M31".to_string()),
            target_ra: Some(0.712),
            target_dec: Some(41.27),
            target_rotation: Some(90.0),
            mosaic_panel: Some(MosaicPanelInfo {
                mosaic_name: "M31".to_string(),
                panel_index: 1,
                total_panels: 4,
                row: 0,
                column: 1,
            }),
            target_light_filters: vec![PlannedLightFilter {
                name: Some("L".to_string()),
                index: Some(0),
            }],
        };
        ctx.current_filter = Some("L".to_string());
        ctx.current_filter_index = Some(1);
        ctx.set_temp_c = Some(-10.0);
        ctx
    }

    /// A save-path template resolves against the whole cursor of the call
    /// that saves the frame, its mosaic panel and planned filters included.
    #[tokio::test]
    async fn a_template_context_carries_the_whole_cursor() {
        let ctx = on_a_mosaic_panel().await;
        let template = ctx.to_template_context();
        assert_eq!(template.target_id.as_deref(), Some("m31-p2"));
        assert_eq!(template.target_rotation, Some(90.0));
        assert_eq!(
            template
                .mosaic_panel
                .as_ref()
                .map(|panel| panel.panel_index),
            Some(1)
        );
        assert_eq!(template.target_light_filters, ctx.target_light_filters);
        assert_eq!(template.current_filter_index, Some(1));
        assert_eq!(template.set_temp_c, Some(-10.0));
    }

    /// A filter move sets the name and slot it carries and leaves the target
    /// alone.
    #[tokio::test]
    async fn a_filter_move_takes_its_name_and_slot() {
        let mut cursor = on_a_mosaic_panel().await.cursor;
        cursor.apply(&CursorMove::FilterChanged {
            name: "Ha".to_string(),
            index: Some(5),
        });
        assert_eq!(cursor.current_filter.as_deref(), Some("Ha"));
        assert_eq!(cursor.current_filter_index, Some(5));
        cursor.apply(&CursorMove::BurstFilter {
            name: None,
            index: None,
        });
        assert_eq!(cursor.current_filter, None);
        assert_eq!(cursor.current_filter_index, None);
        assert_eq!(cursor.target_name.as_deref(), Some("M31"));
    }
}
