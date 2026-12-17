//! The guide star's offsets with the host time each arrived, so the error
//! during one exposure can be read back after it ends.

use std::collections::VecDeque;

/// Steps kept: over an hour at PHD2's usual one to three seconds a step,
/// longer than any single exposure.
pub const GUIDE_TRACE_CAPACITY: usize = 4096;

/// One guide step: the star's offset from the lock position on each mount
/// axis, in guide-camera pixels, and when the host received it.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct GuideTraceStep {
    pub at_unix_ms: i64,
    pub ra_px: f64,
    pub dec_px: f64,
}

/// The most recent guide steps, oldest first.
#[derive(Debug, Clone, Default)]
pub struct GuideTrace {
    steps: VecDeque<GuideTraceStep>,
}

impl GuideTrace {
    /// Add a step received now.
    pub fn record_now(&mut self, ra_px: f64, dec_px: f64) {
        self.record(now_unix_ms(), ra_px, dec_px);
    }

    pub fn record(&mut self, at_unix_ms: i64, ra_px: f64, dec_px: f64) {
        if !(ra_px.is_finite() && dec_px.is_finite()) {
            return;
        }
        if self.steps.len() == GUIDE_TRACE_CAPACITY {
            self.steps.pop_front();
        }
        self.steps.push_back(GuideTraceStep {
            at_unix_ms,
            ra_px,
            dec_px,
        });
    }

    /// The steps received from `from_unix_ms` to `to_unix_ms`, both included.
    pub fn between(&self, from_unix_ms: i64, to_unix_ms: i64) -> Vec<GuideTraceStep> {
        self.steps
            .iter()
            .filter(|s| (from_unix_ms..=to_unix_ms).contains(&s.at_unix_ms))
            .copied()
            .collect()
    }
}

fn now_unix_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_back_the_steps_of_a_window_and_keeps_the_latest() {
        let mut trace = GuideTrace::default();
        for i in 0..(GUIDE_TRACE_CAPACITY as i64 + 10) {
            trace.record(i * 1000, i as f64, 0.0);
        }
        trace.record(0, f64::NAN, 0.0);
        let window = trace.between(5_000 * 1000, 5_002 * 1000);
        assert_eq!(window.len(), 0, "older steps were dropped");
        let last = GUIDE_TRACE_CAPACITY as i64 + 9;
        let window = trace.between((last - 2) * 1000, last * 1000);
        assert_eq!(
            window.iter().map(|s| s.ra_px).collect::<Vec<_>>(),
            vec![(last - 2) as f64, (last - 1) as f64, last as f64]
        );
    }
}
