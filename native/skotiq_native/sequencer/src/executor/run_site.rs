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
/// store alone; a restored run starts from its checkpoint's site
/// ([`Self::restored`]). It also carries the run's clock: where the sky is
/// computed from, and when.
#[derive(Clone)]
pub struct RunSite {
    device_ops: SharedDeviceOps,
    last: Arc<Mutex<Option<(f64, f64)>>>,
    /// A restored run's checkpoint site, held while the store reads no site
    /// or the first site it read after the restore.
    restored: Arc<Mutex<Option<Restored>>>,
    clock: RunClock,
}

#[derive(Clone, Copy)]
struct Restored {
    site: (f64, f64),
    store_then: Option<(f64, f64)>,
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
            restored: Arc::default(),
            clock,
        }
    }

    /// The site of a run restored from a checkpoint that recorded `site`:
    /// the checkpoint's site, until the store's site is edited, and from
    /// then on the store's as for any run. An edit is a store site that
    /// differs from the first one read after the restore, so a site the app
    /// pushes after a host restart is not one. A checkpoint with no site
    /// gives a run that reads the store alone.
    pub fn restored(
        device_ops: SharedDeviceOps,
        clock: RunClock,
        site: Option<(f64, f64)>,
    ) -> Self {
        let run_site = Self::with_clock(device_ops, clock);
        let site = normalized(site);
        if let Some(site) = site {
            *run_site.restored.lock() = Some(Restored {
                site,
                store_then: run_site.store(),
            });
            *run_site.last.lock() = Some(site);
        }
        run_site
    }

    pub fn clock(&self) -> RunClock {
        self.clock.clone()
    }

    /// The site as latitude and longitude in degrees, or `None` when this
    /// run has never had one. (0, 0) is how an unset site arrives and counts
    /// as none.
    pub fn read(&self) -> Option<(f64, f64)> {
        let current = self.store();
        let mut restored = self.restored.lock();
        if let Some(pin) = restored.as_mut() {
            if pin.store_then.is_none() {
                pin.store_then = current;
            }
            if current.is_none() || current == pin.store_then {
                return Some(pin.site);
            }
            *restored = None;
        }
        let mut last = self.last.lock();
        if current.is_some() {
            *last = current;
        }
        *last
    }

    fn store(&self) -> Option<(f64, f64)> {
        normalized(self.device_ops.get_observer_location())
    }
}

fn normalized(site: Option<(f64, f64)>) -> Option<(f64, f64)> {
    let (latitude, longitude) = site.unzip();
    match crate::node::context::normalized_observer_location(latitude, longitude) {
        (Some(latitude), Some(longitude)) => Some((latitude, longitude)),
        _ => None,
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
    fn a_restored_run_takes_its_checkpoints_site_until_the_store_is_edited() {
        let ops = Arc::new(ScriptedDeviceOps::new());
        *ops.observer_location.lock().unwrap() = Some((-33.9, 151.2));
        let site = RunSite::restored(ops.clone(), RunClock::default(), Some((40.0, -74.0)));
        assert_eq!(site.read(), Some((40.0, -74.0)), "the checkpoint's site");

        *ops.observer_location.lock().unwrap() = None;
        assert_eq!(site.read(), Some((40.0, -74.0)), "a clear keeps it");

        *ops.observer_location.lock().unwrap() = Some((46.0, 7.0));
        assert_eq!(site.read(), Some((46.0, 7.0)), "an edit applies");
        *ops.observer_location.lock().unwrap() = Some((-33.9, 151.2));
        assert_eq!(site.read(), Some((-33.9, 151.2)), "the store from then on");

        let no_site = RunSite::restored(ops.clone(), RunClock::default(), Some((0.0, 0.0)));
        assert_eq!(
            no_site.read(),
            Some((-33.9, 151.2)),
            "an unset site is none"
        );
    }

    /// A host restarted with no site, whose app then pushes one, has not
    /// edited the site: the restored run keeps its checkpoint's.
    #[test]
    fn a_site_first_pushed_after_the_restore_is_not_an_edit() {
        let ops = Arc::new(ScriptedDeviceOps::new());
        let site = RunSite::restored(ops.clone(), RunClock::default(), Some((40.0, -74.0)));
        assert_eq!(site.read(), Some((40.0, -74.0)));

        *ops.observer_location.lock().unwrap() = Some((-33.9, 151.2));
        assert_eq!(site.read(), Some((40.0, -74.0)), "the push is not an edit");

        *ops.observer_location.lock().unwrap() = Some((46.0, 7.0));
        assert_eq!(site.read(), Some((46.0, 7.0)), "a later change is");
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
