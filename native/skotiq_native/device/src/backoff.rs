//! How long a client waits before it retries a server.

use std::time::Duration;

/// Exponential backoff with jitter: retry `step` waits
/// `initial * multiplier^step`, capped at `max`, then moved by a random part
/// of a band `jitter` times the delay wide, centered on it. Jitter keeps
/// clients that failed together from retrying together.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Backoff {
    pub initial: Duration,
    pub max: Duration,
    pub multiplier: f64,
    /// Width of the jitter band as a fraction of the delay; 0 for none.
    pub jitter: f64,
    /// When set, a jittered delay is kept between this floor and `max`.
    pub jittered_floor: Option<Duration>,
}

impl Backoff {
    /// The wait before retry `step` (0 is the first retry), for a `sample`
    /// drawn uniformly from `[0, 1)`; the sample is unused without jitter.
    pub fn delay(&self, step: u32, sample: f64) -> Duration {
        let max = self.max.as_secs_f64();
        let exponent = i32::try_from(step).unwrap_or(i32::MAX);
        let capped = (self.initial.as_secs_f64() * self.multiplier.powi(exponent)).min(max);
        if self.jitter <= 0.0 {
            return Duration::from_secs_f64(capped);
        }
        let band = capped * self.jitter;
        let jittered = capped + sample * band - band / 2.0;
        let secs = match self.jittered_floor {
            Some(floor) => jittered.max(floor.as_secs_f64()).min(max),
            None => jittered,
        };
        Duration::from_secs_f64(secs)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn doubling(jitter: f64, jittered_floor: Option<Duration>) -> Backoff {
        Backoff {
            initial: Duration::from_secs(1),
            max: Duration::from_secs(30),
            multiplier: 2.0,
            jitter,
            jittered_floor,
        }
    }

    #[test]
    fn each_retry_doubles_up_to_the_cap() {
        let backoff = doubling(0.0, None);
        let delays: Vec<u64> = (0..7)
            .map(|step| backoff.delay(step, 0.9).as_secs())
            .collect();
        assert_eq!(delays, [1, 2, 4, 8, 16, 30, 30]);
        assert_eq!(backoff.delay(u32::MAX, 0.0), Duration::from_secs(30));
    }

    #[test]
    fn jitter_spreads_the_delay_around_its_center() {
        let backoff = doubling(0.5, None);
        assert_eq!(backoff.delay(1, 0.0), Duration::from_millis(1500));
        assert_eq!(backoff.delay(1, 0.5), Duration::from_secs(2));
        assert_eq!(backoff.delay(1, 1.0), Duration::from_millis(2500));
        // Without a floor the band reaches past the cap.
        assert_eq!(backoff.delay(9, 1.0), Duration::from_millis(37_500));
    }

    #[test]
    fn a_floor_keeps_a_jittered_delay_within_floor_and_cap() {
        let backoff = doubling(0.5, Some(Duration::from_millis(100)));
        assert_eq!(backoff.delay(9, 1.0), Duration::from_secs(30));
        let tiny = Backoff {
            initial: Duration::from_millis(50),
            ..backoff
        };
        assert_eq!(tiny.delay(0, 0.0), Duration::from_millis(100));
    }
}
