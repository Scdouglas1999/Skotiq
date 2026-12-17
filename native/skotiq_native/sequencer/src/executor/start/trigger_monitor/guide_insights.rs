//! Telling the operator what [`crate::guide_insights`] found: a decision row
//! carrying the notice, which the app notifies from, and the run's warning
//! line for it. Neither holds the run.

use super::super::run::DecisionLog;
use crate::executor::ExecutorEvent;
use crate::guide_insights::GuideInsight;

/// Record `insight` and return the warning line to send on the run's events.
pub(super) fn tell(decisions: &DecisionLog, insight: &GuideInsight) -> ExecutorEvent {
    let continuation = crate::executor::rig_noticed_continuation(
        insight.source,
        &insight.problem,
        insight.kind.is_suggestion(),
        insight.details.clone(),
    );
    tracing::warn!("[GUIDE_INSIGHT] {}", continuation.operator_message);
    let (decision, line) = continuation.split();
    decisions.send(decision);
    line.into_event()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::decision::RunNotice;
    use crate::guide_insights::GuideInsightKind;
    use std::sync::Arc;

    fn told(kind: GuideInsightKind) -> (crate::decision::DecisionEvent, ExecutorEvent) {
        let (tx, mut rx) = tokio::sync::broadcast::channel(4);
        let decisions = DecisionLog {
            tx,
            run_id: Arc::default(),
            enabled: Arc::new(std::sync::atomic::AtomicBool::new(true)),
        };
        let insight = GuideInsight {
            kind,
            source: "Guide settings",
            problem: "the corrections may be chasing the seeing.".to_string(),
            details: serde_json::json!({}),
        };
        let line = tell(&decisions, &insight);
        (rx.try_recv().expect("a decision row"), line)
    }

    #[test]
    fn the_tuning_hint_is_told_as_a_suggestion_on_its_row_and_its_line() {
        let (row, line) = told(GuideInsightKind::ChasingNoise);
        let expected = RunNotice::Suggestion {
            source: "Guide settings".to_string(),
            suggestion: "the corrections may be chasing the seeing.".to_string(),
        };
        assert_eq!(row.notice, Some(expected.clone()));
        assert_eq!(row.summary, crate::executor::RIG_SUGGESTION_SUMMARY);
        match line {
            ExecutorEvent::NoticedWarning { notice, .. } => assert_eq!(notice, expected),
            other => panic!("expected the notice's warning line, got {other:?}"),
        }
    }

    #[test]
    fn the_rig_going_wrong_is_still_told_as_a_problem() {
        for kind in [
            GuideInsightKind::PolarAlignment,
            GuideInsightKind::MountPulled,
            GuideInsightKind::ScopesMoving,
        ] {
            let (row, _) = told(kind);
            assert!(
                matches!(row.notice, Some(RunNotice::ProblemNoticed { .. })),
                "{kind:?} told as {:?}",
                row.notice
            );
            assert_eq!(row.summary, crate::executor::RIG_NOTICED_SUMMARY);
        }
    }
}
