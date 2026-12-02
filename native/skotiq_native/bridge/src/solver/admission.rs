//! One solve per frame.

use crate::error::SkotiqError;
use skotiq_imaging::PlateSolveResult;
use std::collections::HashMap;
use std::sync::{Arc, OnceLock, Weak};
use tokio::sync::{watch, Mutex};

/// Solves currently running, keyed by the frame they are solving.
///
/// The solver gate (`skotiq_platesolve::acquire_solve_gate`) serializes
/// solves; it does not stop two callers from solving the *same frame twice in
/// a row*, and a second blind solve throws away
/// the position hint the first caller had. One frame has one answer, so the
/// second caller waits for the first caller's result instead of launching a
/// solver of its own.
type SolveOutcome = Result<PlateSolveResult, String>;
type SolveRegistry = std::sync::Mutex<HashMap<String, Weak<FrameSolve>>>;
static IN_FLIGHT_SOLVES: OnceLock<SolveRegistry> = OnceLock::new();

fn in_flight_solves() -> &'static SolveRegistry {
    IN_FLIGHT_SOLVES.get_or_init(|| std::sync::Mutex::new(HashMap::new()))
}

/// Each caller retains its frame's answer. The registry itself never keeps an
/// abandoned frame alive.
struct FrameSolve {
    key: String,
    leader: Mutex<()>,
    answer: watch::Sender<Option<SolveOutcome>>,
}

impl FrameSolve {
    fn join(key: String) -> Arc<Self> {
        let mut map = in_flight_solves()
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(active) = map.get(&key).and_then(Weak::upgrade) {
            return active;
        }
        let (answer, _) = watch::channel(None);
        let active = Arc::new(Self {
            key: key.clone(),
            leader: Mutex::new(()),
            answer,
        });
        map.insert(key, Arc::downgrade(&active));
        active
    }

    fn retire(&self) {
        let mut map = in_flight_solves()
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        // A slow follower can drop after a fresh solve has claimed the same path.
        if map
            .get(&self.key)
            .is_some_and(|flight| std::ptr::eq(flight.as_ptr(), self))
        {
            map.remove(&self.key);
        }
    }
}

impl Drop for FrameSolve {
    fn drop(&mut self) {
        self.retire();
    }
}

/// Run `solve` for `file_path`, or — if that exact frame is already being
/// solved — wait for the running solve and return its result.
///
/// `label` names the caller in the log.
pub(super) async fn coalesced_solve<F, Fut>(
    file_path: &str,
    label: &str,
    solve: F,
) -> Result<PlateSolveResult, SkotiqError>
where
    F: FnOnce() -> Fut,
    Fut: std::future::Future<Output = Result<PlateSolveResult, SkotiqError>>,
{
    // Canonicalize so `./frame.fits` and `/tmp/frame.fits` are one frame. A
    // path that cannot be canonicalized (not yet written, odd mount) keys on
    // its own spelling rather than failing the solve.
    let key = std::fs::canonicalize(file_path)
        .map(|p| p.to_string_lossy().into_owned())
        .unwrap_or_else(|_| file_path.to_string());

    let frame = FrameSolve::join(key);

    // Dropping an interrupted leader releases this lock. Exactly one waiter
    // can replace it, and every waiter checks for a completed answer first.
    let _leader = frame.leader.lock().await;
    if let Some(outcome) = frame.answer.borrow().as_ref() {
        tracing::info!(
            "Plate solve ({label}): using the shared answer for {}",
            frame.key
        );
        return outcome.clone().map_err(SkotiqError::operation_failed);
    }
    let result = solve().await;
    frame
        .answer
        .send_replace(Some(result.clone().map_err(|error| error.to_string())));
    // A later, independent call must solve again, even when an earlier caller
    // has not yet resumed to collect its copy of this answer.
    frame.retire();
    result
}

/// One frame, one solve.
#[cfg(test)]
mod tests {
    use super::coalesced_solve;
    use crate::error::SkotiqError;
    use skotiq_imaging::PlateSolveResult;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    fn result_at(ra: f64) -> PlateSolveResult {
        PlateSolveResult {
            success: true,
            ra,
            pixel_scale: 1.29,
            ..PlateSolveResult::default()
        }
    }

    /// Two callers of one frame run one solver; the second takes the first
    /// caller's answer.
    #[tokio::test]
    async fn two_callers_on_one_frame_run_one_solver() {
        let runs = AtomicUsize::new(0);
        let finish = tokio::sync::Notify::new();
        let path = "/tmp/skotiq-coalesce-one-frame.fits";
        let solve = || async {
            runs.fetch_add(1, Ordering::SeqCst);
            finish.notified().await;
            Ok(result_at(42.0))
        };
        let mut first = Box::pin(coalesced_solve(path, "near", solve));
        let mut second = Box::pin(coalesced_solve(path, "blind", || async {
            runs.fetch_add(1, Ordering::SeqCst);
            Ok(result_at(1.0))
        }));
        assert!(futures::poll!(&mut first).is_pending());
        assert!(futures::poll!(&mut second).is_pending());
        finish.notify_waiters();
        let (first, second) = tokio::join!(first, second);

        assert_eq!(runs.load(Ordering::SeqCst), 1, "a second solver ran");
        assert_eq!(first.unwrap().ra, 42.0);
        assert_eq!(
            second.unwrap().ra,
            42.0,
            "the follower must get the leader's answer, not a blind re-solve"
        );
    }

    /// A solve has started by the time its first poll returns.
    #[tokio::test]
    async fn a_lone_blind_solve_starts_at_once() {
        let runs = AtomicUsize::new(0);
        let path = "/tmp/skotiq-coalesce-starts-at-once.fits";
        let mut blind = Box::pin(coalesced_solve(path, "blind", || async {
            runs.fetch_add(1, Ordering::SeqCst);
            std::future::pending().await
        }));
        assert!(futures::poll!(&mut blind).is_pending());
        assert_eq!(
            runs.load(Ordering::SeqCst),
            1,
            "a blind solve waited before it started"
        );
    }

    /// Coalescing is per frame, not a global one-solve-per-process rule.
    #[tokio::test]
    async fn two_frames_still_get_two_solves() {
        let runs = Arc::new(AtomicUsize::new(0));
        let solve = |runs: Arc<AtomicUsize>| async move {
            runs.fetch_add(1, Ordering::SeqCst);
            Ok::<_, SkotiqError>(result_at(1.0))
        };

        coalesced_solve("/tmp/skotiq-coalesce-a.fits", "near", || {
            solve(runs.clone())
        })
        .await
        .unwrap();
        coalesced_solve("/tmp/skotiq-coalesce-b.fits", "near", || {
            solve(runs.clone())
        })
        .await
        .unwrap();

        assert_eq!(runs.load(Ordering::SeqCst), 2);
    }

    #[tokio::test]
    async fn a_follower_that_resumes_after_a_newer_solve_began_keeps_its_own_answer() {
        let key = "skotiq-coalesce-late-follower.fits";
        let first_done = tokio::sync::Notify::new();
        let mut first = Box::pin(coalesced_solve(key, "first", || async {
            first_done.notified().await;
            Ok(result_at(42.0))
        }));
        assert!(futures::poll!(&mut first).is_pending());
        let mut follower = Box::pin(coalesced_solve(key, "first follower", || async {
            panic!("the follower ran a solver of its own");
        }));
        assert!(futures::poll!(&mut follower).is_pending());
        first_done.notify_waiters();
        assert_eq!(first.await.unwrap().ra, 42.0);

        // This later request began after the first solve returned. The
        // follower still belongs to the earlier solve, even across this one.
        let finish = tokio::sync::Notify::new();
        let mut fresh = Box::pin(coalesced_solve(key, "later", || async {
            finish.notified().await;
            Ok(result_at(7.0))
        }));
        assert!(futures::poll!(&mut fresh).is_pending());
        assert_eq!(follower.await.unwrap().ra, 42.0);
        // Dropping the last caller of the old solve must leave the new one registered.
        let mut later_follower = Box::pin(coalesced_solve(key, "later follower", || async {
            panic!("the earlier solve removed the new registration");
        }));
        assert!(futures::poll!(&mut later_follower).is_pending());
        finish.notify_waiters();
        let (fresh, later_follower) = tokio::join!(fresh, later_follower);
        assert_eq!(fresh.unwrap().ra, 7.0);
        assert_eq!(later_follower.unwrap().ra, 7.0);
    }

    #[tokio::test]
    async fn a_follower_arriving_during_publication_gets_the_finished_result() {
        let key = "skotiq-coalesce-published.fits";
        let frame = super::FrameSolve::join(key.into());
        // Freeze publication just before the leader retires the entry.
        frame.answer.send_replace(Some(Ok(result_at(42.0))));
        let mut follower = Box::pin(coalesced_solve(key, "follower", || async {
            panic!("a published solve is still available");
        }));
        let std::task::Poll::Ready(result) = futures::poll!(&mut follower) else {
            panic!("a late subscriber missed the published answer");
        };
        assert_eq!(result.unwrap().ra, 42.0);
    }

    #[tokio::test]
    async fn interrupted_leader_is_replaced_once_for_all_waiting_callers() {
        let path = "skotiq-coalesce-interrupted.fits";
        let mut interrupted = Box::pin(coalesced_solve(path, "interrupted", std::future::pending));
        assert!(futures::poll!(&mut interrupted).is_pending());

        let runs = AtomicUsize::new(0);
        let finish = tokio::sync::Notify::new();
        let wait = || {
            coalesced_solve(path, "waiting", || async {
                runs.fetch_add(1, Ordering::SeqCst);
                finish.notified().await;
                Ok(result_at(7.0))
            })
        };
        let mut first = Box::pin(wait());
        let mut second = Box::pin(wait());
        assert!(futures::poll!(&mut first).is_pending());
        assert!(futures::poll!(&mut second).is_pending());
        drop(interrupted);
        assert!(futures::poll!(&mut first).is_pending());
        assert!(futures::poll!(&mut second).is_pending());
        finish.notify_waiters();
        let (first, second) = tokio::join!(first, second);
        assert_eq!(runs.load(Ordering::SeqCst), 1);
        assert_eq!(first.unwrap().ra, 7.0);
        assert_eq!(second.unwrap().ra, 7.0);
    }

    #[tokio::test]
    async fn cancelling_the_only_caller_retires_its_pending_frame() {
        let key = "skotiq-coalesce-pending-blind.fits";
        let mut blind = Box::pin(coalesced_solve(key, "blind", std::future::pending));
        assert!(futures::poll!(&mut blind).is_pending());
        assert!(super::in_flight_solves().lock().unwrap().contains_key(key));
        drop(blind);
        assert!(!super::in_flight_solves().lock().unwrap().contains_key(key));
    }

    /// A finished solve must release its frame, or the first solve of a file
    /// would be the only solve of that file for the life of the process —
    /// re-solving after a re-point would silently return the old answer.
    #[tokio::test]
    async fn a_finished_solve_releases_its_frame() {
        let runs = Arc::new(AtomicUsize::new(0));
        let path = "/tmp/skotiq-coalesce-sequential.fits";
        let solve = |runs: Arc<AtomicUsize>| async move {
            runs.fetch_add(1, Ordering::SeqCst);
            Ok::<_, SkotiqError>(result_at(7.0))
        };

        coalesced_solve(path, "near", || solve(runs.clone()))
            .await
            .unwrap();
        coalesced_solve(path, "near", || solve(runs.clone()))
            .await
            .unwrap();

        assert_eq!(runs.load(Ordering::SeqCst), 2);
    }
}
