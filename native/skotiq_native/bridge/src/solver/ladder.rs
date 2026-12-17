//! The escalation one frame's solve runs: the caller's radius around its
//! hint, then a wide one, then blind when the operator allows a blind solve,
//! all inside the operator's timeout.

use crate::error::SkotiqError;
use skotiq_imaging::PlateSolveResult;
use skotiq_platesolve::acquire_solve_gate;
use std::future::Future;
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::MutexGuard;

const DEFAULT_SOLVER_TIMEOUT_SECS: u32 = 60;
const MAX_SOLVER_TIMEOUT_SECS: u32 = 3600;

pub(super) fn validate_solver_timeout(timeout_secs: Option<u32>) -> Result<u32, SkotiqError> {
    let timeout = timeout_secs.unwrap_or(DEFAULT_SOLVER_TIMEOUT_SECS);
    if timeout == 0 || timeout > MAX_SOLVER_TIMEOUT_SECS {
        return Err(SkotiqError::invalid_parameter(format!(
            "Plate-solve timeout must be between 1 and {MAX_SOLVER_TIMEOUT_SECS} seconds"
        )));
    }
    Ok(timeout)
}

/// The radius a hinted solve widens to before it gives up on the hint.
///
/// 30° is the whole pole region for a polar-alignment frame and far more than
/// any live pointing error, so a hint that is merely stale still lands inside
/// it. A hint that is wrong by more than this is not a hint.
pub(crate) const WIDE_SEARCH_RADIUS_DEG: f64 = 30.0;

/// Shortest rung worth starting. Below this the solver cannot finish and the
/// time is better spent reporting the failure.
const MIN_LADDER_RUNG_SECS: f64 = 3.0;

/// Share of the budget the hinted rungs may spend between them before the
/// blind rung gets the rest.
///
/// A hinted solve succeeds in seconds or not at all — the rig's failed hinted
/// attempts came back in about a second — so half is already far more than
/// they need, and reserving the other half means a stale hint never costs the
/// frame its blind solve.
const HINTED_BUDGET_FRACTION: f64 = 0.5;

/// Floor under the hinted rungs' share, so a short configured timeout still
/// gives the fast path a fair chance.
const MIN_HINTED_BUDGET_SECS: f64 = 15.0;

/// Below this there is no point starting the blind rung.
const MIN_BLIND_BUDGET_SECS: f64 = 10.0;

/// What a solve with no position says when the operator does not allow a
/// blind solve.
pub(crate) const NEEDS_A_POSITION: &str = "This solve needs a position: connect the mount or \
     choose a target, or turn on Blind solve in Settings > Plate solving.";

/// Whether a solve may search the whole sky, as the operator's Blind solve
/// setting says.
fn blind_solve_allowed() -> bool {
    skotiq_sequencer::executor_handle()
        .run_config()
        .allow_blind_solve
}

/// Smallest total budget a caller may configure.
const MIN_SOLVE_BUDGET_SECS: f64 = 5.0;

/// How far the async watchdog sits beyond the solver's own process timeouts.
///
/// Each rung hands the solver its own deadline, so the solver kills its child,
/// says "ASTAP timed out after N seconds" and releases the gate. This watchdog
/// is only for a solve that wedges somewhere other than the child process, so
/// it must fire strictly later, or one frame is reported as two separate
/// failures of itself.
const SOLVE_WATCHDOG_MARGIN_SECS: f64 = 5.0;

/// Where the telescope is thought to be, and how far around that to look.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct SolvePosition {
    /// Degrees, not hours.
    pub(crate) ra_degrees: f64,
    pub(crate) dec_degrees: f64,
    pub(crate) search_radius_deg: f64,
}

/// How one frame's budget is split between the hinted rungs and the blind one.
/// Seconds; `0.0` means "do not attempt".
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct SolveBudget {
    pub(crate) hinted_secs: f64,
    pub(crate) blind_secs: f64,
}

/// Split a frame's solve budget so the whole ladder fits inside it.
///
/// The operator configured a timeout for solving this frame and that is what
/// the frame is allowed to take. Running each rung for the full timeout would
/// silently triple it.
pub(crate) fn split_solve_budget(total_secs: f64, has_hint: bool) -> SolveBudget {
    split_budget(total_secs, has_hint, blind_solve_allowed())
}

fn split_budget(total_secs: f64, has_hint: bool, allow_blind: bool) -> SolveBudget {
    let total = if total_secs.is_finite() {
        total_secs.clamp(MIN_SOLVE_BUDGET_SECS, f64::from(MAX_SOLVER_TIMEOUT_SECS))
    } else {
        f64::from(DEFAULT_SOLVER_TIMEOUT_SECS)
    };

    if !has_hint {
        return SolveBudget {
            hinted_secs: 0.0,
            blind_secs: if allow_blind { total } else { 0.0 },
        };
    }
    if !allow_blind {
        return SolveBudget {
            hinted_secs: total,
            blind_secs: 0.0,
        };
    }

    // The blind search is the backup, so the hinted searches never take its
    // share: it keeps at least MIN_BLIND_BUDGET_SECS, and a timeout too short
    // for both floors is split evenly.
    let mut hinted = (total * HINTED_BUDGET_FRACTION)
        .max(MIN_HINTED_BUDGET_SECS)
        .min(total - MIN_BLIND_BUDGET_SECS);
    if hinted < MIN_LADDER_RUNG_SECS {
        hinted = total * HINTED_BUDGET_FRACTION;
    }
    if hinted < MIN_LADDER_RUNG_SECS {
        // Too short for two searches: the one around the position runs.
        hinted = total;
    }
    SolveBudget {
        hinted_secs: hinted,
        blind_secs: total - hinted,
    }
}

/// The radii a hinted solve tries, in order.
///
/// A caller who already asked for the wide radius (or wider) does not get the
/// same solve run twice.
pub(crate) fn ladder_radii(requested_deg: f64) -> Vec<f64> {
    if !requested_deg.is_finite() || requested_deg <= 0.0 {
        return vec![WIDE_SEARCH_RADIUS_DEG];
    }
    if requested_deg >= WIDE_SEARCH_RADIUS_DEG {
        return vec![requested_deg];
    }
    vec![requested_deg, WIDE_SEARCH_RADIUS_DEG]
}

/// Run the escalation ladder for one frame: the caller's radius, then
/// [`WIDE_SEARCH_RADIUS_DEG`], then blind.
///
/// Uncoalesced on purpose: it runs INSIDE [`super::admission::coalesced_solve`],
/// which holds the frame's single-flight entry for the whole ladder.
pub(super) async fn solve_ladder(
    file_path: &str,
    hint: Option<SolvePosition>,
    timeout_secs: Option<u32>,
    scale_arcsec_per_px: Option<f64>,
    downsample: Option<u32>,
) -> Result<PlateSolveResult, SkotiqError> {
    // Without a solver every rung fails the same way at once; the answer is
    // that there is none, not a list of searches that never ran.
    if !skotiq_platesolve::is_solver_available() {
        return Ok(empty_solve_result(
            skotiq_imaging::PlateSolveFailure::SolverNotInstalled,
            skotiq_platesolve::NO_SOLVER_GUIDANCE,
        ));
    }
    let total = f64::from(validate_solver_timeout(timeout_secs)?);
    if !std::path::Path::new(file_path).exists() {
        return Err(SkotiqError::io_error(format!(
            "File not found: {}",
            file_path
        )));
    }
    run_ladder(
        hint,
        total,
        blind_solve_allowed(),
        |position, rung_secs, gate| {
            solve_once(
                file_path,
                position,
                rung_secs,
                scale_arcsec_per_px,
                downsample,
                gate,
            )
        },
    )
    .await
}

/// The solver gate as one ladder holds it, from before its first rung to
/// after its last: each rung's worker keeps a share until it has reaped its
/// child, so a canceled ladder still keeps other solvers out until its last
/// process is gone.
type HeldGate = Arc<MutexGuard<'static, ()>>;

/// The gate for a solve near `position` (or blind).
async fn take_gate(position: Option<SolvePosition>) -> HeldGate {
    let label = if position.is_some() { "near" } else { "blind" };
    Arc::new(acquire_solve_gate(label).await)
}

/// The ladder itself, with `rung` running one solve (near a position or
/// blind, with a process timeout in seconds, holding the gate it is given).
async fn run_ladder<F, Fut>(
    hint: Option<SolvePosition>,
    total: f64,
    allow_blind: bool,
    mut rung: F,
) -> Result<PlateSolveResult, SkotiqError>
where
    F: FnMut(Option<SolvePosition>, u32, HeldGate) -> Fut,
    Fut: Future<Output = Result<PlateSolveResult, SkotiqError>>,
{
    // The budget and the watchdog start once this frame holds the gate: a
    // solve queued behind another one is not charged for the wait, which the
    // caller can still cancel by dropping this future.
    if hint.is_none() && !allow_blind {
        return Ok(empty_solve_result(
            skotiq_imaging::PlateSolveFailure::Other,
            NEEDS_A_POSITION,
        ));
    }
    let gate = take_gate(hint).await;
    let budget = split_budget(total, hint.is_some(), allow_blind);
    let watchdog = Duration::from_secs_f64(total + SOLVE_WATCHDOG_MARGIN_SECS);

    let ladder = async {
        let mut tried: Vec<String> = Vec::new();
        let mut last: Option<PlateSolveResult> = None;

        if let Some(hint) = hint {
            let deadline = Instant::now() + Duration::from_secs_f64(budget.hinted_secs);
            for radius in ladder_radii(hint.search_radius_deg) {
                let remaining = deadline
                    .saturating_duration_since(Instant::now())
                    .as_secs_f64();
                if remaining < MIN_LADDER_RUNG_SECS {
                    break;
                }
                let position = SolvePosition {
                    search_radius_deg: radius,
                    ..hint
                };
                let result = rung(Some(position), rung_timeout(remaining), gate.clone()).await?;
                if result.success {
                    tracing::info!(
                        "Plate solve: solved within {:.0}° of RA {:.2}°, Dec {:.2}° in {:.1}s",
                        radius,
                        hint.ra_degrees,
                        hint.dec_degrees,
                        result.solve_time_secs
                    );
                    return Ok(result);
                }
                tracing::warn!(
                    "Plate solve: no solution within {:.0}° of RA {:.2}°, Dec {:.2}° ({}); escalating",
                    radius,
                    hint.ra_degrees,
                    hint.dec_degrees,
                    result.error.as_deref().unwrap_or("no solution found")
                );
                tried.push(format!("{radius:.0}° around the hint"));
                last = Some(result);
            }
        }

        if budget.blind_secs >= MIN_LADDER_RUNG_SECS {
            let result = rung(None, rung_timeout(budget.blind_secs), gate.clone()).await?;
            if result.success {
                tracing::info!(
                    "Plate solve: solved BLIND in {:.1}s after {} hinted attempt(s)",
                    result.solve_time_secs,
                    tried.len()
                );
                return Ok(result);
            }
            tried.push("a blind solve".to_string());
            last = Some(result);
        }

        // Everything failed. The operator gets the list, because a bare "plate
        // solve failed" against a stale hint reads as "solving is broken".
        let mut result = last.unwrap_or_else(|| {
            empty_solve_result(
                skotiq_imaging::PlateSolveFailure::Other,
                "No solve was attempted",
            )
        });
        result.success = false;
        result.error = Some(match hint {
            Some(hint) if !allow_blind => format!(
                "No solution found for this frame. Tried {} near RA {:.2}°, Dec {:.2}°. \
                 Blind solve is off, so the whole sky was not searched.",
                tried.join(", then "),
                hint.ra_degrees,
                hint.dec_degrees
            ),
            Some(hint) => format!(
                "No solution found for this frame. Tried {} near RA {:.2}°, Dec {:.2}°.",
                tried.join(", then "),
                hint.ra_degrees,
                hint.dec_degrees
            ),
            None => format!(
                "No solution found for this frame. Tried {}.",
                tried.join(", then ")
            ),
        });
        Ok(result)
    };

    match tokio::time::timeout(watchdog, ladder).await {
        Ok(result) => result,
        Err(_) => Err(SkotiqError::operation_failed(format!(
            "Plate solve did not return within {:.0} seconds",
            watchdog.as_secs_f64()
        ))),
    }
}

/// Seconds a rung hands the solver as its own process timeout: the rung's whole
/// remaining budget, so the solver — not a watchdog racing it — decides the
/// attempt is over, kills the child and says so.
fn rung_timeout(secs: f64) -> u32 {
    secs.ceil().clamp(1.0, f64::from(MAX_SOLVER_TIMEOUT_SECS)) as u32
}

/// A failed result with nothing measured in it, for the case where no solver
/// ever ran.
pub(super) fn empty_solve_result(
    failure: skotiq_imaging::PlateSolveFailure,
    error: &str,
) -> PlateSolveResult {
    PlateSolveResult {
        success: false,
        error: Some(error.to_string()),
        failure: Some(failure),
        ..PlateSolveResult::default()
    }
}

/// One run of the solver on `file_path`: near `position` when there is one,
/// else blind, told the field scale either way.
async fn solve_once(
    file_path: &str,
    position: Option<SolvePosition>,
    timeout_secs: u32,
    scale_arcsec_per_px: Option<f64>,
    downsample: Option<u32>,
    gate: HeldGate,
) -> Result<PlateSolveResult, SkotiqError> {
    match position {
        Some(hint) => tracing::info!(
            "Plate solving near RA:{:.2}°, Dec:{:.2}°: {}",
            hint.ra_degrees,
            hint.dec_degrees,
            file_path
        ),
        None => tracing::info!("Blind plate solving: {}", file_path),
    }

    // External solvers are blocking subprocesses: off the async runtime, with
    // the timeout passed to the process runner, which kills and reaps the
    // child on expiry.
    let owned_path = std::path::PathBuf::from(file_path);
    run_solver_worker(gate, move || match position {
        Some(hint) => skotiq_platesolve::solve_near_with_timeout(
            &owned_path,
            hint.ra_degrees,
            hint.dec_degrees,
            hint.search_radius_deg,
            timeout_secs,
            scale_arcsec_per_px,
            downsample,
        ),
        None => skotiq_platesolve::blind_solve_with_timeout(
            &owned_path,
            timeout_secs,
            scale_arcsec_per_px,
            downsample,
        ),
    })
    .await
}

async fn run_solver_worker(
    gate: HeldGate,
    solve: impl FnOnce() -> PlateSolveResult + Send + 'static,
) -> Result<PlateSolveResult, SkotiqError> {
    tokio::task::spawn_blocking(move || {
        // Dropping the async waiter cannot stop a blocking solver process.
        // Keep other processes out until this worker has reaped its child.
        let _gate = gate;
        solve()
    })
    .await
    .map_err(|error| SkotiqError::operation_failed(format!("Plate-solve task failed: {error}")))
}

#[cfg(test)]
mod tests {
    use super::super::admission::coalesced_solve;
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering as AtomicOrdering};

    /// A stale hint is the common case, not the exceptional one: the manual
    /// solve button hinted from coordinates hours old and ASTAP said "No
    /// solution found!" inside a second. Widening has to happen before the
    /// operator is told solving is broken.
    #[test]
    fn a_narrow_hint_widens_before_it_gives_up() {
        assert_eq!(ladder_radii(5.0), vec![5.0, WIDE_SEARCH_RADIUS_DEG]);
    }

    /// A caller who already asked for the wide radius does not pay for the
    /// same search twice — polar alignment asks for exactly this.
    #[test]
    fn a_hint_that_is_already_wide_is_not_searched_twice() {
        assert_eq!(ladder_radii(WIDE_SEARCH_RADIUS_DEG), vec![30.0]);
        assert_eq!(ladder_radii(45.0), vec![45.0]);
    }

    /// A radius of zero or nonsense is not a search instruction.
    #[test]
    fn a_meaningless_radius_falls_back_to_the_wide_one() {
        assert_eq!(ladder_radii(0.0), vec![WIDE_SEARCH_RADIUS_DEG]);
        assert_eq!(ladder_radii(-3.0), vec![WIDE_SEARCH_RADIUS_DEG]);
        assert_eq!(ladder_radii(f64::NAN), vec![WIDE_SEARCH_RADIUS_DEG]);
    }

    /// Every rung together must fit in the timeout the operator set. Running
    /// each for the full timeout would silently triple the frame's cost.
    #[test]
    fn the_whole_ladder_fits_inside_the_configured_timeout() {
        let budget = split_budget(90.0, true, true);
        assert!(budget.hinted_secs > 0.0 && budget.blind_secs > 0.0);
        assert!(
            budget.hinted_secs + budget.blind_secs <= 90.0 + 1e-9,
            "{budget:?} outruns the operator's timeout"
        );
        assert!(
            budget.blind_secs >= 30.0,
            "the blind rung must still beat the 26.5s a blind solve took on the rig: {budget:?}"
        );
    }

    /// With no hint there is only the blind rung, so it gets everything.
    #[test]
    fn a_frame_with_no_hint_spends_the_whole_budget_solving_blind() {
        let budget = split_budget(90.0, false, true);
        assert_eq!(budget.hinted_secs, 0.0);
        assert_eq!(budget.blind_secs, 90.0);
    }

    /// With a blind backup allowed, a short timeout still leaves the blind
    /// search its share: the hinted searches never take the whole budget.
    #[test]
    fn a_short_budget_still_reserves_the_blind_search() {
        let budget = split_budget(20.0, true, true);
        assert_eq!(budget.blind_secs, MIN_BLIND_BUDGET_SECS);
        assert_eq!(budget.hinted_secs, 10.0);
        let budget = split_budget(12.0, true, true);
        assert_eq!((budget.hinted_secs, budget.blind_secs), (6.0, 6.0));
    }

    /// With Blind solve off, the searches around the position take the whole
    /// budget, and a solve with no position gets none.
    #[test]
    fn with_blind_solve_off_only_the_hinted_searches_run() {
        let budget = split_budget(20.0, true, false);
        assert_eq!((budget.hinted_secs, budget.blind_secs), (20.0, 0.0));
        let budget = split_budget(90.0, false, false);
        assert_eq!(budget.blind_secs, 0.0);
    }

    /// The rungs a ladder runs, in order, when every one fails: whether each
    /// had a position, and its radius.
    async fn rungs_of_a_failing_ladder(
        hint: Option<SolvePosition>,
        allow_blind: bool,
    ) -> (Vec<Option<f64>>, PlateSolveResult) {
        let mut rungs = Vec::new();
        let result = run_ladder(hint, 60.0, allow_blind, |position, _secs, _gate| {
            rungs.push(position.map(|p| p.search_radius_deg));
            async { Ok(PlateSolveResult::default()) }
        })
        .await
        .unwrap();
        (rungs, result)
    }

    const NEAR_M42: SolvePosition = SolvePosition {
        ra_degrees: 84.0465,
        dec_degrees: -5.5435,
        search_radius_deg: 5.0,
    };

    /// Blind solve on: around the position, then 30 degrees, then blind.
    #[tokio::test]
    async fn with_blind_solve_on_the_blind_search_is_the_last_backup() {
        let (rungs, result) = rungs_of_a_failing_ladder(Some(NEAR_M42), true).await;
        assert_eq!(rungs, vec![Some(5.0), Some(WIDE_SEARCH_RADIUS_DEG), None]);
        assert!(!result.error.unwrap().contains("Blind solve is off"));
    }

    /// Blind solve off: the searches around the position widen to 30 degrees
    /// and stop there, and the failure says why the sky was not searched.
    #[tokio::test]
    async fn with_blind_solve_off_the_whole_sky_is_never_searched() {
        let (rungs, result) = rungs_of_a_failing_ladder(Some(NEAR_M42), false).await;
        assert_eq!(rungs, vec![Some(5.0), Some(WIDE_SEARCH_RADIUS_DEG)]);
        assert!(result.error.unwrap().contains("Blind solve is off"));
    }

    /// No position and Blind solve off: nothing runs, and the solve says it
    /// needs a position or Blind solve.
    #[tokio::test]
    async fn with_no_position_and_blind_solve_off_the_solve_asks_for_one() {
        let (rungs, result) = rungs_of_a_failing_ladder(None, false).await;
        assert!(rungs.is_empty());
        assert_eq!(result.error.as_deref(), Some(NEEDS_A_POSITION));
        let (rungs, _) = rungs_of_a_failing_ladder(None, true).await;
        assert_eq!(rungs, vec![None]);
    }

    /// A nonsense timeout from the wire cannot produce a zero-length rung.
    #[test]
    fn an_impossible_timeout_is_clamped_rather_than_obeyed() {
        let budget = split_budget(0.0, true, true);
        assert!(budget.hinted_secs >= MIN_SOLVE_BUDGET_SECS);
        let budget = split_budget(f64::NAN, false, true);
        assert_eq!(budget.blind_secs, f64::from(DEFAULT_SOLVER_TIMEOUT_SECS));
    }

    /// ASTAP owns each rung's deadline, so it kills its own child and says so
    /// instead of being abandoned by a watchdog that fired at the same second.
    #[test]
    fn astap_gets_the_rungs_whole_budget_and_the_watchdog_sits_behind_it() {
        let budget = split_budget(90.0, false, true);
        assert_eq!(rung_timeout(budget.blind_secs), 90);
        assert!(
            f64::from(rung_timeout(budget.blind_secs)) >= budget.blind_secs,
            "ASTAP must not be killed before the rung gives up"
        );
        assert!(
            90.0 + SOLVE_WATCHDOG_MARGIN_SECS > f64::from(rung_timeout(budget.blind_secs)),
            "the watchdog must fire after ASTAP's own timeout, not with it"
        );
    }

    /// A solve queued behind another solve that holds the gate longer than
    /// this solve's whole timeout still gets that timeout once it runs: the
    /// first rung starts with the full hinted budget and the watchdog does not
    /// count the wait.
    #[tokio::test]
    async fn a_queued_solve_gets_its_whole_timeout_once_the_gate_is_free() {
        let held = acquire_solve_gate("master").await;
        let holder = tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs_f64(
                1.0 + SOLVE_WATCHDOG_MARGIN_SECS + 1.0,
            ))
            .await;
            drop(held);
        });
        let hint = SolvePosition {
            ra_degrees: 10.0,
            dec_degrees: 41.0,
            search_radius_deg: WIDE_SEARCH_RADIUS_DEG,
        };
        let mut rungs = Vec::new();
        let result = run_ladder(Some(hint), 1.0, true, |position, rung_secs, _gate| {
            rungs.push((position.is_some(), rung_secs));
            async {
                Ok(PlateSolveResult {
                    success: true,
                    ..PlateSolveResult::default()
                })
            }
        })
        .await;
        holder.await.unwrap();
        assert!(
            result.is_ok_and(|r| r.success),
            "the queued solve was abandoned"
        );
        let budget = split_budget(1.0, true, true);
        assert_eq!(rungs, vec![(true, rung_timeout(budget.hinted_secs))]);
    }

    #[tokio::test]
    async fn canceling_the_waiter_keeps_the_gate_until_its_worker_finishes() {
        let (started, running) = tokio::sync::oneshot::channel();
        let (release, finish) = std::sync::mpsc::channel();
        let gate = take_gate(None).await;
        let worker = tokio::spawn(run_solver_worker(gate, move || {
            started.send(()).unwrap();
            finish.recv().expect("the test releases the solver worker");
            PlateSolveResult::default()
        }));
        running.await.unwrap();
        worker.abort();
        assert!(worker.await.unwrap_err().is_cancelled());

        let mut next = Box::pin(acquire_solve_gate("next"));
        assert!(
            futures::poll!(&mut next).is_pending(),
            "a second solver was admitted while the first was running"
        );
        release.send(()).unwrap();
        drop(next.await);
    }

    /// The escalation must live inside the single-flight entry, so a second
    /// caller waiting on the same frame gets the answer the ladder ENDED on
    /// rather than the rung it started with. Two callers, one ladder, one
    /// escalated result.
    #[tokio::test]
    async fn a_follower_receives_the_escalated_result_not_the_first_rung() {
        let runs = AtomicUsize::new(0);
        let finish = tokio::sync::Notify::new();
        let path =
            std::env::temp_dir().join(format!("sk-ladder-coalesce-{}.fits", std::process::id()));
        std::fs::write(&path, b"not a real frame").expect("scratch file");
        let key = path.to_string_lossy();

        let ladder = || {
            coalesced_solve(&key, "test", || async {
                runs.fetch_add(1, AtomicOrdering::SeqCst);
                finish.notified().await;
                let mut escalated = empty_solve_result(
                    skotiq_imaging::PlateSolveFailure::NoMatch,
                    "first rung failed",
                );
                escalated.success = true;
                escalated.error = None;
                escalated.ra = 42.0;
                Ok(escalated)
            })
        };
        let mut leader = Box::pin(ladder());
        let mut follower = Box::pin(ladder());
        // Drive both callers into admission before the leader can finish.
        assert!(futures::poll!(&mut leader).is_pending());
        assert!(futures::poll!(&mut follower).is_pending());
        finish.notify_waiters();
        let (leader, follower) = tokio::join!(leader, follower);
        let leader = leader.expect("leader result");
        let follower = follower.expect("follower result");

        assert_eq!(
            runs.load(AtomicOrdering::SeqCst),
            1,
            "the ladder must run once for one frame"
        );
        assert!(leader.success && follower.success);
        assert_eq!(
            follower.ra, 42.0,
            "the follower got a rung's answer instead of the ladder's"
        );

        let _ = std::fs::remove_file(&path);
    }

    /// With no solver installed nothing is tried, so the answer says there is
    /// no solver instead of listing searches that never ran.
    #[tokio::test]
    async fn a_frame_with_no_solver_installed_names_no_search() {
        if skotiq_platesolve::is_solver_available() {
            eprintln!("skipped: this machine has a plate solver installed");
            return;
        }
        let path =
            std::env::temp_dir().join(format!("sk-ladder-message-{}.fits", std::process::id()));
        std::fs::write(&path, b"not a real frame").expect("scratch file");

        let result = solve_ladder(
            &path.to_string_lossy(),
            Some(SolvePosition {
                ra_degrees: 341.84,
                dec_degrees: 58.13,
                search_radius_deg: 5.0,
            }),
            Some(30),
            None,
            None,
        )
        .await
        .expect("a failed solve is a result, not an error");

        assert!(!result.success);
        assert_eq!(
            result.error.as_deref(),
            Some(skotiq_platesolve::NO_SOLVER_GUIDANCE)
        );

        let _ = std::fs::remove_file(&path);
    }
}
