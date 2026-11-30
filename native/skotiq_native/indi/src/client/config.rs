//! Reader status, protocol and reconnection configuration types.

use super::*;

/// Where the connection's reader stands.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReaderStatus {
    Running,
    Stopped,
    Crashed,
    Restarting,
}

#[derive(Debug, Clone)]
pub struct ProtocolConfig {
    pub preferred_version: String,
}

impl Default for ProtocolConfig {
    fn default() -> Self {
        Self {
            preferred_version: DEFAULT_PROTOCOL_VERSION.to_string(),
        }
    }
}

/// Reconnection configuration with jitter support
#[derive(Debug, Clone)]
pub struct ReconnectionConfig {
    /// Base delay for exponential backoff
    pub base_delay_secs: u64,
    pub max_delay_secs: u64,
    pub max_attempts: u32,
    /// Whether to add jitter (randomness) to prevent thundering herd
    pub use_jitter: bool,
    /// Jitter factor (0.0 to 1.0, default 0.3 = 30% variation)
    pub jitter_factor: f64,
}

impl Default for ReconnectionConfig {
    fn default() -> Self {
        Self {
            base_delay_secs: 1,
            max_delay_secs: 30,
            max_attempts: 5,
            use_jitter: true,
            jitter_factor: 0.3,
        }
    }
}

impl ReconnectionConfig {
    /// Calculate delay for a given attempt number with optional jitter.
    ///
    /// The jitter is sampled from the owning client's PRNG so concurrent
    /// clients do not collapse onto identical retry schedules.
    pub fn calculate_delay(&self, attempt: u32, rng: &JitterRng) -> Duration {
        let jitter = if self.use_jitter {
            self.jitter_factor
        } else {
            0.0
        };
        let backoff = skotiq_device::backoff::Backoff {
            initial: Duration::from_secs(self.base_delay_secs),
            max: Duration::from_secs(self.max_delay_secs),
            multiplier: 2.0,
            jitter,
            jittered_floor: Some(Duration::from_millis(100)),
        };
        let sample = if jitter > 0.0 {
            jitter_sample(rng)
        } else {
            0.0
        };
        backoff.delay(attempt.saturating_sub(1), sample)
    }
}
