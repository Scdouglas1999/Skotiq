//! The clock a run reads. Production runs read the wall clock; tests pin a
//! [`MockClock`] so time-of-day logic (dark, dawn, meridian, end times) is
//! reproducible.

use std::sync::Arc;
use std::time::Duration;

use chrono::{DateTime, Utc};

/// A source of the current UTC instant.
pub trait Clock: Send + Sync + std::fmt::Debug {
    fn now_utc(&self) -> DateTime<Utc>;

    fn now_timestamp(&self) -> i64 {
        self.now_utc().timestamp()
    }
}

/// The wall clock.
#[derive(Debug, Clone, Copy, Default)]
pub struct WallClock;

impl Clock for WallClock {
    fn now_utc(&self) -> DateTime<Utc> {
        Utc::now()
    }
}

pub fn default_clock() -> Arc<dyn Clock> {
    Arc::new(WallClock)
}

/// The one clock a run reads: its steps, trigger monitor, recovery driver
/// and trigger state share it. Defaults to the wall clock.
#[derive(Clone, Debug)]
pub struct RunClock(Arc<dyn Clock>);

impl RunClock {
    pub fn new(clock: Arc<dyn Clock>) -> Self {
        Self(clock)
    }

    /// Unix time in milliseconds.
    pub fn now_millis(&self) -> i64 {
        self.0.now_utc().timestamp_millis()
    }

    /// Unix time in seconds, to the microsecond.
    pub fn now_secs_f64(&self) -> f64 {
        self.0.now_utc().timestamp_micros() as f64 / 1e6
    }
}

impl Default for RunClock {
    fn default() -> Self {
        Self(default_clock())
    }
}

impl std::ops::Deref for RunClock {
    type Target = dyn Clock;

    fn deref(&self) -> &Self::Target {
        &*self.0
    }
}

impl From<Arc<dyn Clock>> for RunClock {
    fn from(clock: Arc<dyn Clock>) -> Self {
        Self(clock)
    }
}

impl<C: Clock + 'static> From<Arc<C>> for RunClock {
    fn from(clock: Arc<C>) -> Self {
        Self(clock)
    }
}

/// A clock pinned to one instant that moves only when a test calls
/// [`MockClock::advance`] or [`MockClock::set`], from any task.
#[derive(Debug)]
pub struct MockClock {
    now: parking_lot::RwLock<DateTime<Utc>>,
}

impl MockClock {
    /// Build a MockClock pinned to the given RFC3339 / ISO-8601 instant.
    /// Panics on a malformed input — this is a test-only helper, so a
    /// parse failure is a programmer error, not a runtime fallback.
    pub fn at(time_iso: &str) -> Arc<Self> {
        let parsed = DateTime::parse_from_rfc3339(time_iso)
            .unwrap_or_else(|err| {
                panic!("MockClock::at — input {time_iso:?} is not RFC3339: {err}")
            })
            .with_timezone(&Utc);
        Arc::new(Self {
            now: parking_lot::RwLock::new(parsed),
        })
    }

    /// Build a MockClock pinned to the given UTC `DateTime`. Useful when
    /// the test already has a `DateTime<Utc>` in hand (e.g., from
    /// `Utc.with_ymd_and_hms`).
    pub fn from_datetime(when: DateTime<Utc>) -> Arc<Self> {
        Arc::new(Self {
            now: parking_lot::RwLock::new(when),
        })
    }

    /// Build a MockClock at the Unix epoch — handy when the test only cares
    /// about relative time and not the absolute instant.
    pub fn epoch() -> Arc<Self> {
        Self::from_datetime(DateTime::<Utc>::from_timestamp(0, 0).expect("epoch is valid"))
    }

    /// Advance the mock clock by the given duration. The duration is added
    /// using `chrono::Duration::from_std`; durations larger than
    /// `i64::MAX` nanoseconds will panic — fine for tests, which never go
    /// near that.
    pub fn advance(&self, duration: Duration) {
        let mut guard = self.now.write();
        let chrono_dur = chrono::Duration::from_std(duration)
            .expect("MockClock::advance — duration overflowed chrono::Duration");
        *guard += chrono_dur;
    }

    /// Set the mock clock to a specific instant.
    pub fn set(&self, when: DateTime<Utc>) {
        *self.now.write() = when;
    }
}

impl Clock for MockClock {
    fn now_utc(&self) -> DateTime<Utc> {
        *self.now.read()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wall_clock_advances() {
        let c = WallClock;
        let t0 = c.now_utc();
        std::thread::sleep(std::time::Duration::from_millis(2));
        let t1 = c.now_utc();
        assert!(t1 >= t0);
    }

    #[test]
    fn mock_clock_pins_and_advances() {
        let c = MockClock::at("2026-01-15T22:00:00Z");
        let t0 = c.now_utc();
        // Don't hard-code the timestamp — DST and epoch-conversion are
        // exactly the kind of brittleness MockClock is meant to dodge.
        // Assert the relative semantics: advance by 3600s, timestamp goes
        // up by 3600.
        c.advance(Duration::from_secs(3600));
        let t1 = c.now_utc();
        assert_eq!(t1.timestamp(), t0.timestamp() + 3600);
        // And the pinned start matches our ISO string: parse the ISO
        // ourselves, confirm we landed on the same instant.
        let expected = chrono::DateTime::parse_from_rfc3339("2026-01-15T22:00:00Z")
            .unwrap()
            .with_timezone(&Utc);
        assert_eq!(t0, expected);
    }

    #[test]
    fn mock_clock_set() {
        let c = MockClock::epoch();
        assert_eq!(c.now_utc().timestamp(), 0);
        let later = DateTime::<Utc>::from_timestamp(1_700_000_000, 0).unwrap();
        c.set(later);
        assert_eq!(c.now_utc().timestamp(), 1_700_000_000);
    }
}
