//! The observing site and the clock a run reads.

use crate::device_ops::SharedDeviceOps;
use crate::scheduling::RunClock;
use parking_lot::Mutex;
use std::sync::Arc;

/// The run's view of the host's one site store (the device layer's
/// [`crate::device_ops::SiteOps`]), read again at each step and monitor tick
/// so an edit applies from the next one. A read that finds no site (cleared,
/// or the store busy) gives the last site this run had: flip and horizon math
/// without a site would be unsafe. One per run, so a new run starts from the
/// store alone. It also carries the run's clock: where the sky is computed
/// from, and when.
#[derive(Clone)]
pub struct RunSite {
    device_ops: SharedDeviceOps,
    last: Arc<Mutex<Option<(f64, f64)>>>,
    clock: RunClock,
}

impl RunSite {
    /// A site on the wall clock.
    pub fn new(device_ops: SharedDeviceOps) -> Self {
        Self::with_clock(device_ops, RunClock::default())
    }

    pub fn with_clock(device_ops: SharedDeviceOps, clock: RunClock) -> Self {
        Self {
            device_ops,
            last: Arc::default(),
            clock,
        }
    }

    pub fn clock(&self) -> RunClock {
        self.clock.clone()
    }

    /// The site as latitude and longitude in degrees, or `None` when this
    /// run has never had one. (0, 0) is how an unset site arrives and counts
    /// as none.
    pub fn read(&self) -> Option<(f64, f64)> {
        let (latitude, longitude) = self.device_ops.get_observer_location().unzip();
        let current = match crate::node::context::normalized_observer_location(latitude, longitude)
        {
            (Some(latitude), Some(longitude)) => Some((latitude, longitude)),
            _ => None,
        };
        let mut last = self.last.lock();
        if current.is_some() {
            *last = current;
        }
        *last
    }
}

impl std::fmt::Debug for RunSite {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RunSite")
            .field("last", &*self.last.lock())
            .finish_non_exhaustive()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::executor::scenario_sim_tests::ScriptedDeviceOps;

    #[test]
    fn an_edit_is_read_and_a_clear_keeps_the_last_site() {
        let ops = Arc::new(ScriptedDeviceOps::new());
        let site = RunSite::new(ops.clone());
        assert_eq!(site.read(), None);

        *ops.observer_location.lock().unwrap() = Some((40.0, -74.0));
        assert_eq!(site.read(), Some((40.0, -74.0)));
        *ops.observer_location.lock().unwrap() = Some((-33.9, 151.2));
        assert_eq!(site.read(), Some((-33.9, 151.2)));

        *ops.observer_location.lock().unwrap() = None;
        assert_eq!(site.read(), Some((-33.9, 151.2)));
        *ops.observer_location.lock().unwrap() = Some((0.0, 0.0));
        assert_eq!(site.read(), Some((-33.9, 151.2)));

        let next_run = RunSite::new(ops);
        assert_eq!(next_run.read(), None, "a new run starts from the store");
    }

    #[test]
    fn clones_share_the_last_site() {
        let ops = Arc::new(ScriptedDeviceOps::new());
        let site = RunSite::new(ops.clone());
        let step = site.clone();
        *ops.observer_location.lock().unwrap() = Some((46.0, 7.0));
        assert_eq!(site.read(), Some((46.0, 7.0)));
        *ops.observer_location.lock().unwrap() = None;
        assert_eq!(step.read(), Some((46.0, 7.0)));
    }
}
