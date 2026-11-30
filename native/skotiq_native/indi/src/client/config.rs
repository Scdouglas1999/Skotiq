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
        // Calculate base exponential delay: base * 2^(attempt-1)
        let base = Duration::from_secs(self.base_delay_secs);
        let max = Duration::from_secs(self.max_delay_secs);

        let exponential_delay = base
            .checked_mul(2u32.pow(attempt.saturating_sub(1)))
            .unwrap_or(max)
            .min(max);

        if self.use_jitter && self.jitter_factor > 0.0 {
            // Add jitter: delay * (1 - jitter_factor/2 + random * jitter_factor)
            // This gives a range of [delay * (1 - jitter_factor/2), delay * (1 + jitter_factor/2)]
            let jitter_range = exponential_delay.as_secs_f64() * self.jitter_factor;
            let random_factor = jitter_sample(rng) * jitter_range - (jitter_range / 2.0);
            let jittered_secs = (exponential_delay.as_secs_f64() + random_factor).max(0.1);
            Duration::from_secs_f64(jittered_secs.min(max.as_secs_f64()))
        } else {
            exponential_delay
        }
    }
}
