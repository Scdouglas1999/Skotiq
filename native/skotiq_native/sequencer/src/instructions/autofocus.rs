//! The autofocus instruction: one admitted run at a time, and a failed run
//! that notifies and lets the sequence continue.

use super::*;

/// Where the focuser is, or `None` with no focuser or a driver that will not
/// answer. Read either side of a sweep so a failure notice can name the focus
/// the run kept.
/// Which filter an autofocus run focuses through.
///
/// A filter with no offset from the reference is not focused as if it were
/// the reference. The run focuses through the reference instead, and says
/// so. With no reference to move to, it refuses.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct AutofocusFilterChoice {
    /// The filter to move to. `None` leaves the wheel where it is.
    pub filter: Option<String>,
    /// Told when the requested filter was not usable.
    pub note: Option<String>,
}

pub(crate) fn choose_autofocus_filter(
    requested: Option<&str>,
    current: Option<&str>,
    reference: Option<&str>,
    offsets: &std::collections::HashMap<String, i32>,
) -> Result<AutofocusFilterChoice, String> {
    let clean = |name: Option<&str>| {
        name.map(str::trim)
            .filter(|name| !name.is_empty())
            .map(str::to_string)
    };
    let reference = clean(reference);
    let requested = clean(requested);
    let target = requested.clone().or_else(|| clean(current));
    let Some(target) = target else {
        return Ok(AutofocusFilterChoice {
            filter: None,
            note: None,
        });
    };
    let known = crate::instructions::filter::known_filter_offset_from(
        reference.as_deref(),
        offsets,
        &target,
    )
    .is_ok();
    if known {
        return Ok(AutofocusFilterChoice {
            filter: requested,
            note: None,
        });
    }
    if let Some(reference) = reference {
        return Ok(AutofocusFilterChoice {
            note: Some(format!(
                "Autofocus was going to use {target}, which has no focus offset from {reference}. Focusing on {reference} instead"
            )),
            filter: Some(reference),
        });
    }
    Err(format!(
        "Autofocus was going to use {target}, which has no focus offset from the reference filter. Add the offset, or name the reference filter"
    ))
}

pub(crate) async fn read_autofocus_position(ctx: &InstructionContext) -> Option<i32> {
    ctx.run
        .device_ops
        .focuser_get_position(ctx.run.rig.focuser_id.as_deref()?)
        .await
        .ok()
}

/// Tell the operator that `source` did not converge and that imaging carries
/// on: the continuation decision row (see [`record_autofocus_failed_continuing`])
/// and a Warning in the run's feed naming the cause and where the focuser is.
/// A Warning, not an Error: every sequencer Error is reported as a failed
/// sequence, and this run has not failed.
pub(crate) async fn notify_autofocus_failed_continuing(
    ctx: &InstructionContext,
    source: &str,
    result: &InstructionResult,
    position_before: Option<i32>,
) {
    let line = record_autofocus_failed_continuing(
        ctx,
        source,
        serde_json::json!({ "node_id": ctx.node_id }),
        result,
        position_before,
    )
    .await;
    tracing::warn!("{}", line.message);
    if let Some(event_tx) = &ctx.run.event_tx {
        let _ = event_tx.send(line.into_event());
    }
}

/// Write the run's one decision row for an autofocus that did not converge
/// while imaging carries on, the row the app raises its "Autofocus failed —
/// continuing" notification from, with the fields of `context` added to its
/// details. Every autofocus that carries on records it here, once. Returns
/// the run's warning line for it, which carries the row's notice.
pub(crate) async fn record_autofocus_failed_continuing(
    ctx: &InstructionContext,
    source: &str,
    context: serde_json::Value,
    result: &InstructionResult,
    position_before: Option<i32>,
) -> crate::executor::NoticeLine {
    let position_after = read_autofocus_position(ctx).await;
    let origin_restored = result
        .data
        .as_ref()
        .and_then(|data| data.get("autofocus_origin_restored"))
        .and_then(serde_json::Value::as_bool);
    // Why: the result's `message` is only set when the focus pipeline has a
    // specific diagnostic; the failure itself is the status.
    let reason = result
        .message
        .clone()
        .unwrap_or_else(|| "autofocus did not converge".to_string());
    let continuation = crate::executor::autofocus_failure_continuation(
        source,
        context,
        &reason,
        position_before,
        position_after,
        origin_restored,
    );
    let (decision, line) = continuation.split();
    ctx.run.emit_decision(decision);
    line
}

/// A run-up exactly equal to the backlash leaves the gear train on the very
/// edge of its dead band, where a step of motor slop puts the drawtube on the
/// wrong face — so the run-up always clears the figure by a margin: a quarter
/// of it, but never less than one sweep step, and never less than
/// [`MIN_RUN_UP_MARGIN_STEPS`] on a focuser whose steps are tiny.
/// The phrase that identifies a landing-verification failure — autofocus
/// moving to the fitted position and then measuring a materially worse HFR
/// there.
///
/// Held as a constant because Dart matches on it: two of these in a row on the
/// same focuser is the signature of an uncalibrated or changed drive train, and
/// is what re-opens the offer to measure its backlash
/// (`packages/skotiq_core/lib/src/providers/focuser_backlash_provider.dart`,
/// `autofocusLandingVerificationFailureMarker`). Rewording the sentence without
/// this constant would silently stop that offer from ever appearing again.
pub const LANDING_VERIFICATION_FAILURE_PHRASE: &str = "but the frame taken there measures HFR";

const RUN_UP_MARGIN_DIVISOR: i32 = 4;
const MIN_RUN_UP_MARGIN_STEPS: i32 = 10;

/// Which figure the final run-up was sized from. Reported so the run's log and
/// its result say whose number moved the focuser.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RunUpSource {
    /// A backlash figure the operator typed in. Outranks everything else.
    OperatorEntered,
    /// A backlash figure this app measured on this focuser.
    Measured,
    /// No figure for this focuser: run back to the sweep's own start.
    SweepStart,
}

impl RunUpSource {
    pub fn label(self) -> &'static str {
        match self {
            Self::OperatorEntered => "the backlash you entered",
            Self::Measured => "the measured backlash",
            Self::SweepStart => "the sweep start (no backlash figure for this focuser)",
        }
    }
}

/// Steps to run back below best focus, and whose figure that came from.
///
/// The precedence is the point of this function. An operator who has measured
/// their own focuser, or who knows this drive train, must never have their
/// number quietly replaced by one the app worked out — so a non-zero
/// `operator_backlash_in` wins outright, and the measured figure is only
/// consulted when the operator has left theirs at the shipped 0.
///
/// `None` means there is no figure at all, and the caller falls back to the
/// sweep start.
fn resolve_run_up(
    operator_backlash_in: i32,
    measured_backlash: Option<i32>,
    step_size: i32,
) -> (Option<i32>, RunUpSource) {
    let clear = |backlash: i32| {
        let margin = (backlash / RUN_UP_MARGIN_DIVISOR)
            .max(step_size)
            .max(MIN_RUN_UP_MARGIN_STEPS);
        backlash.saturating_add(margin)
    };

    if operator_backlash_in > 0 {
        return (
            Some(clear(operator_backlash_in)),
            RunUpSource::OperatorEntered,
        );
    }
    // A measured zero is a real result — "this focuser has no backlash worth
    // compensating" — and it is not a figure to size a run-up from, so it
    // falls through to the sweep-start rule like an absent measurement.
    match measured_backlash.filter(|steps| *steps > 0) {
        Some(steps) => (Some(clear(steps)), RunUpSource::Measured),
        None => (None, RunUpSource::SweepStart),
    }
}

/// Where the final move must start from so that best focus is reached moving
/// UPWARD — the same direction every sweep point was measured in.
///
/// With a backlash figure in hand the run-up is that figure plus a margin, and
/// nothing more: a known-good clearance is a shorter, faster move than running
/// all the way back down the sweep.
///
/// With no figure, this is 38bf2b25a's rule unchanged — back at least one
/// sweep step, and at least to the sweep's own start, which is below best
/// focus by construction and inside ground the focuser has just covered. It is
/// blunt, but it is safe without knowing anything about the hardware, which is
/// the situation an uncalibrated focuser is in.
fn final_run_up_position(
    best_position: i32,
    sweep_start: i32,
    operator_backlash_in: i32,
    measured_backlash: Option<i32>,
    step_size: i32,
) -> (i32, RunUpSource) {
    match resolve_run_up(operator_backlash_in, measured_backlash, step_size) {
        // Never below zero, unless the sweep itself already went there: near
        // the bottom of travel a figure-sized run-up commanded a negative
        // position the driver refuses, and a good sweep ended as a failure. A
        // shorter run-up is the best this travel allows.
        (Some(run_up), source) => (
            best_position.saturating_sub(run_up).max(sweep_start.min(0)),
            source,
        ),
        (None, source) => (
            best_position
                .saturating_sub(step_size.max(1))
                .min(sweep_start),
            source,
        ),
    }
}

/// Execute autofocus using V-curve or curve fitting, taking the run's focus
/// admission first.
///
/// Fail-fast: if the gate is already held, returns immediately with the
/// "already running" error so the one-shot / REST layer can surface a typed
/// `DeviceBusy`. Sequence NODES should use [execute_autofocus_for_node]
/// instead, which waits for an in-flight run rather than aborting the run.
pub async fn execute_autofocus(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
    progress_callback: AutofocusProgressSink<'_>,
) -> InstructionResult {
    let Some(guard) = ctx.run.admissions.try_admit(AdmissionClass::Focus) else {
        return InstructionResult::failure(
            "Autofocus is already running on this equipment host".to_string(),
        );
    };
    execute_autofocus_admitted(config, ctx, progress_callback, guard).await
}

/// Execute autofocus for a SEQUENCE NODE, waiting for any in-flight autofocus
/// to release the shared admission gate before running.
///
/// An explicit `Autofocus` node routinely races a concurrently-fired
/// trigger-autofocus: the HFR-degradation / focus-invalidation trigger fires
/// its own run (grabbing the gate) at the same tick the node is dispatched.
/// With plain fail-fast [execute_autofocus] the node then failed with
/// "Autofocus is already running", which aborted the ENTIRE sequence — a
/// benign scheduling race turning into a night-ending failure. A node must
/// never abort the run for this reason: wait for the in-flight run to finish
/// (the operator asked for an autofocus HERE), then perform this node's own
/// run. Bounded so a leaked/stuck gate can't hang the sequence forever.
pub async fn execute_autofocus_for_node(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
    progress_callback: AutofocusProgressSink<'_>,
    pause: &crate::node::context::PauseGate,
) -> InstructionResult {
    // An autofocus run is at most a few minutes (per-node timeout); cap the
    // admission wait generously above that so a genuine concurrent run always
    // completes first, while a leaked gate still surfaces as a failure rather
    // than hanging.
    const MAX_ADMISSION_WAIT: Duration = Duration::from_secs(600);
    let Some(guard) = admit_autofocus_run_waiting(&ctx.run.admissions, MAX_ADMISSION_WAIT).await
    else {
        return InstructionResult::failure(
            "Autofocus could not start: another autofocus held the \
             equipment for over 10 minutes"
                .to_string(),
        );
    };
    execute_autofocus_admitted_with_pause(config, ctx, progress_callback, guard, pause).await
}

/// Take the focus admission from `admissions`, waiting (bounded) for any
/// in-flight autofocus to release it. `None` on timeout.
pub(crate) async fn admit_autofocus_run_waiting(
    admissions: &AdmissionRecord,
    max_wait: Duration,
) -> Option<Admission> {
    tokio::time::timeout(max_wait, async {
        let mut announced = false;
        loop {
            if let Some(guard) = admissions.try_admit(AdmissionClass::Focus) {
                return guard;
            }
            if !announced {
                announced = true;
                tracing::info!(
                    "Autofocus node deferring to an in-flight autofocus run; \
                     waiting for it to finish before starting this node's run"
                );
            }
            sleep(Duration::from_millis(200)).await;
        }
    })
    .await
    .ok()
}

/// Execute a run for a caller that already holds the focus [Admission]. This
/// is public so the bridge can translate an admission rejection into the
/// typed `DeviceBusy` error expected by the REST layer.
///
/// One-shot callers have no run to pause, so this entry point uses the
/// never-paused gate. Sequence callers go through
/// [execute_autofocus_admitted_with_pause].
pub async fn execute_autofocus_admitted(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
    progress_callback: AutofocusProgressSink<'_>,
    guard: Admission,
) -> InstructionResult {
    execute_autofocus_admitted_with_pause(
        config,
        ctx,
        progress_callback,
        guard,
        &crate::node::context::PauseGate::default(),
    )
    .await
}

/// [execute_autofocus_admitted] with the run's operator-pause handle attached,
/// so the V-curve sweep holds between sample points instead of driving the
/// focuser and opening the shutter for the rest of the sweep while the UI
/// says PAUSED.
pub async fn execute_autofocus_admitted_with_pause(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
    progress_callback: AutofocusProgressSink<'_>,
    guard: Admission,
    pause: &crate::node::context::PauseGate,
) -> InstructionResult {
    // Every autofocus inside a run (the node, the interval and HFR triggers,
    // the post-flip and recovery refocus) comes through here, and each
    // caller's own progress callback keeps only its node's progress line. The
    // sweep's points and its outcome also go out on the run's event channel,
    // so the focus panel follows a run's autofocus live.
    let focuser_before = read_autofocus_position(ctx).await;
    let Some(event_tx) = ctx.run.event_tx.clone() else {
        let result = run_autofocus_admitted(config, ctx, progress_callback, guard, pause).await;
        return focus_not_found_when_missed(result, focuser_before);
    };
    let focuser_id = ctx.run.rig.focuser_id.clone().unwrap_or_default();
    let forwarding = |percent: f64, progress: &AutofocusProgress| {
        if let Some(sweep) = progress.sweep() {
            let _ = event_tx.send(crate::executor::ExecutorEvent::AutofocusProgress {
                focuser_id: focuser_id.clone(),
                detail: sweep.to_json(),
            });
        }
        if let Some(cb) = progress_callback {
            cb(percent, progress);
        }
    };
    let result = run_autofocus_admitted(config, ctx, Some(&forwarding), guard, pause).await;
    let result_json = (result.status == NodeStatus::Success)
        .then(|| result.data.as_ref().map(|data| data.to_string()))
        .flatten();
    let _ = event_tx.send(crate::executor::ExecutorEvent::AutofocusFinished {
        focuser_id,
        status: result.status,
        message: result.message.clone(),
        result_json,
    });
    focus_not_found_when_missed(result, focuser_before)
}

/// A failed sweep that did not lose a device missed focus, a stopped one
/// included: the focuser is back where it started and the run carries on at
/// that focus (a failed autofocus never parks the rig or ends the night).
fn focus_not_found_when_missed(
    mut result: InstructionResult,
    focuser_before: Option<i32>,
) -> InstructionResult {
    if result.status == NodeStatus::Failure
        && matches!(result.setback(), None | Some(Setback::Canceled))
    {
        result.setback = Some(Setback::FocusNotFound { focuser_before });
    }
    result
}

async fn run_autofocus_admitted(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
    progress_callback: AutofocusProgressSink<'_>,
    _guard: Admission,
    pause: &crate::node::context::PauseGate,
) -> InstructionResult {
    // Before the filter the run starts on is read: a sweep through the dark
    // slot measures nothing, and restoring to it afterwards would leave the
    // next capture there too.
    if let Err(result) = leave_dark_slot_for_capture(ctx, "Autofocus").await {
        return result;
    }

    let mut effective_config = config.clone();

    // Resolve the imaging filter at runtime. A sequence can reach the same AF
    // node through different filter branches, so choosing per-filter exposure,
    // binning, gain, and offset during Dart serialization would be wrong.
    let mut original_filter: Option<(String, i32)> = None;
    let mut filter_names = Vec::new();
    let needs_filter_context = !config.filter_settings.is_empty()
        || config
            .filter
            .as_deref()
            .is_some_and(|name| !name.trim().is_empty());
    if needs_filter_context {
        if let Some(filterwheel_id) = ctx.run.rig.filterwheel_id.as_deref() {
            let position = match ctx
                .run
                .device_ops
                .filterwheel_get_position(filterwheel_id)
                .await
            {
                Ok(position) if position >= 0 => position,
                Ok(position) => {
                    return InstructionResult::failure(format!(
                        "Cannot start autofocus while the filter wheel reports moving position {}",
                        position
                    ))
                }
                Err(error) => {
                    return InstructionResult::failure(format!(
                        "Cannot read the current filter before autofocus: {}",
                        error
                    ))
                    .caused_by(&error)
                }
            };
            filter_names = match ctx
                .run
                .device_ops
                .filterwheel_get_names(filterwheel_id)
                .await
            {
                Ok(names) => names,
                Err(error) => {
                    return InstructionResult::failure(format!(
                        "Cannot read filter names before autofocus: {}",
                        error
                    ))
                    .caused_by(&error)
                }
            };
            let Some(name) = filter_names.get(position as usize).cloned() else {
                return InstructionResult::failure(format!(
                    "Filter wheel position {} has no configured name; autofocus cannot apply per-filter settings safely",
                    position
                ));
            };
            original_filter = Some((name, position));
        } else if config
            .filter
            .as_deref()
            .is_some_and(|name| !name.trim().is_empty())
        {
            return InstructionResult::failure(format!(
                "Autofocus is configured to use filter \"{}\", but no filter wheel is connected",
                config.filter.as_deref().unwrap_or_default().trim()
            ));
        }
    }

    let active_filter_name = original_filter
        .as_ref()
        .map(|(name, _)| name.as_str())
        .or(ctx.current_filter.as_deref());
    let active_override = active_filter_name
        .and_then(|name| {
            let mut keys: Vec<&String> = config.filter_settings.keys().collect();
            keys.sort_unstable();
            match skotiq_device::match_filter_slot(&keys, name) {
                skotiq_device::FilterSlotMatch::Slot(slot) => config.filter_settings.get(keys[slot]),
                skotiq_device::FilterSlotMatch::Ambiguous(_) => {
                    tracing::warn!(
                        "Autofocus settings for \"{}\" could be several filters' rows; using the default settings",
                        name.trim()
                    );
                    None
                }
                skotiq_device::FilterSlotMatch::Missing => None,
            }
        })
        .cloned();
    if let Some(filter_config) = &active_override {
        if let Some(exposure) = filter_config.af_exposure_time {
            effective_config.exposure_duration = exposure;
        }
        effective_config.binning = filter_config.binning;
        effective_config.gain = filter_config.gain;
        effective_config.offset = filter_config.offset;
    }

    let requested_filter = active_override
        .as_ref()
        .and_then(|settings| settings.af_filter_name.as_deref())
        .filter(|name| !name.trim().is_empty())
        .or(effective_config.filter.as_deref())
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .map(str::to_string);
    let requested_filter = match choose_autofocus_filter(
        requested_filter.as_deref(),
        original_filter.as_ref().map(|(name, _)| name.as_str()),
        ctx.run.rig.filter_focus_reference.as_deref(),
        &ctx.run.rig.filter_focus_offsets,
    ) {
        Ok(choice) => {
            if let Some(note) = choice.note {
                tracing::info!("{note}");
            }
            choice.filter
        }
        Err(reason) => return InstructionResult::failure(reason),
    };

    if let Err(message) = validate_autofocus_config(&effective_config) {
        return InstructionResult::failure(message);
    }

    let mut guiding_was_paused = false;
    let mut rms_before = None;
    if effective_config.disable_guiding_during_af {
        let guider_status = match ctx.run.device_ops.guider_get_status().await {
            Ok(status) => status,
            Err(error) => {
                return InstructionResult::failure(format!(
                "Autofocus is configured to pause guiding, but guider status could not be read: {}",
                error
            ))
                .caused_by(&error)
            }
        };
        if guider_status.is_guiding {
            if let Err(error) = ctx
                .run
                .device_ops
                .guider_stop_for(crate::GuidingStopReason::Autofocus)
                .await
            {
                return InstructionResult::failure(format!(
                    "Autofocus is configured to pause guiding, but guiding could not be stopped: {}",
                    error
                )).caused_by(&error);
            }
            guiding_was_paused = true;
            rms_before = Some(guider_status.rms_total);
            if let Some(trigger_state) = &ctx.run.trigger_state {
                let mut state = trigger_state.write().await;
                state.set_guiding_enabled(false);
                state.set_guide_star_lost(false);
            }
        }
    }

    let mut filter_restore_required = false;
    let pre_af_embodied_offset = match &ctx.run.trigger_state {
        Some(ts) => ts.read().await.latches.last_applied_filter_offset,
        None => 0,
    };
    let mut pre_run_error = None;
    let mut measured_filter = original_filter.as_ref().map(|(name, _)| name.clone());
    if let Some(target_name) = requested_filter.as_deref() {
        match &original_filter {
            Some((_, original_position)) => {
                match skotiq_device::match_filter_slot(&filter_names, target_name)
                    .into_slot(&filter_names, target_name)
                {
                    Ok(target_position) if target_position as i32 == *original_position => {}
                    Ok(target_position) => {
                        // The wheel may move before verification fails, so restoration
                        // responsibility begins before the command is sent.
                        filter_restore_required = true;
                        let slot_name = filter_names[target_position].clone();
                        measured_filter = Some(slot_name.clone());
                        if let Err(error) =
                            move_autofocus_filter(ctx, &slot_name, target_position as i32, true)
                                .await
                        {
                            pre_run_error = Some(
                                InstructionResult::failure(format!(
                                    "Failed to switch to autofocus filter \"{}\": {}",
                                    slot_name, error
                                ))
                                .caused_by(&error),
                            );
                        }
                    }
                    Err(reason) => {
                        pre_run_error = Some(InstructionResult::failure(format!(
                            "Autofocus filter: {reason}"
                        )));
                    }
                }
            }
            None => {
                pre_run_error = Some(InstructionResult::failure(format!(
                    "Autofocus is configured to use filter \"{}\", but no filter wheel is connected",
                    target_name
                )));
            }
        }
    }

    let mut result = match pre_run_error {
        Some(failure) => failure,
        None => execute_autofocus_attempts(&effective_config, ctx, progress_callback, pause).await,
    };
    if result.status == NodeStatus::Success {
        if measured_filter.is_none() {
            measured_filter = wheel_filter_name(ctx).await;
        }
        if let (Some(filter), Some(serde_json::Value::Object(data))) =
            (measured_filter, result.data.as_deref_mut())
        {
            data.insert(
                AF_MEASURED_FILTER_KEY.to_string(),
                serde_json::Value::String(filter),
            );
        }
    }

    if filter_restore_required {
        if let Some((original_name, original_position)) = &original_filter {
            // On success, AF found a new focus position for the AF filter so
            // returning to the original filter must apply its configured
            // offset. On failure or cancellation, AF returned the focuser to
            // its post-entry position, so restore the wheel without requiring
            // an offset row and reverse only the offset delta that entry
            // actually applied (no-op when entry did not shift the focuser).
            let apply_offset = result.status == NodeStatus::Success;
            if let Err(error) =
                move_autofocus_filter(ctx, original_name, *original_position, apply_offset).await
            {
                result = append_autofocus_cleanup_failure(
                    result,
                    format!(
                        "failed to restore original filter \"{}\" at position {}: {}",
                        original_name, original_position, error
                    ),
                )
                .caused_by(&error);
            } else if !apply_offset {
                if let Err(error) = crate::instructions::filter::apply_focus_offset_value(
                    original_name,
                    pre_af_embodied_offset,
                    ctx,
                    None,
                )
                .await
                {
                    result = append_autofocus_cleanup_failure(
                        result,
                        format!(
                            "failed to restore pre-AF focus offset ({}) for filter \"{}\": {}",
                            pre_af_embodied_offset, original_name, error
                        ),
                    )
                    .caused_by(&error);
                }
            }
        }
    }

    if guiding_was_paused {
        result = resume_guiding_after_autofocus(ctx, result, rms_before).await;
    }

    result
}

/// The name of the filter the wheel is on, as the wheel names it; None
/// without a wheel or a reading.
async fn wheel_filter_name(ctx: &InstructionContext) -> Option<String> {
    let wheel = ctx.run.rig.filterwheel_id.as_deref()?;
    let position = ctx
        .run
        .device_ops
        .filterwheel_get_position(wheel)
        .await
        .ok()?;
    let names = ctx.run.device_ops.filterwheel_get_names(wheel).await.ok()?;
    usize::try_from(position)
        .ok()
        .and_then(|slot| names.get(slot).cloned())
}

/// Data key on a found focus: the filter the sweep measured through, which
/// is the autofocus filter when one is set.
pub(crate) const AF_MEASURED_FILTER_KEY: &str = "filter_name";

/// Extra sweeps an autofocus run may take to follow focus that lies beyond
/// its sweep. They do not use the operator's attempts.
const MAX_AF_RECENTERS: u32 = 2;

/// Data key on a failed sweep whose lowest HFR was at its edge: the position
/// to sweep around next.
const AF_RECENTER_AT_KEY: &str = "af_recenter_at";

pub(crate) async fn execute_autofocus_attempts(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
    progress_callback: AutofocusProgressSink<'_>,
    pause: &crate::node::context::PauseGate,
) -> InstructionResult {
    let attempts = config.number_of_attempts.max(1);
    let mut attempt = 1;
    let mut sweep_center = None;
    let mut recenters = 0;
    // Coarse focus runs once per autofocus: after it, rings at the first
    // point are a sweep's failure like any other.
    let mut check_for_rings = true;
    loop {
        if !pause.wait_while_paused(&ctx.cancellation_token).await {
            return InstructionResult::canceled("Autofocus canceled while paused");
        }
        let result = execute_autofocus_sweep_around(
            config,
            ctx,
            progress_callback,
            pause,
            sweep_center,
            check_for_rings,
        )
        .await;
        if !matches!(result.status, NodeStatus::Failure) {
            return result;
        }
        if result
            .data
            .as_ref()
            .and_then(|data| data.get("autofocus_origin_restored"))
            .and_then(serde_json::Value::as_bool)
            == Some(false)
        {
            return result;
        }
        // Stars too far out of focus to sweep: move by the size of their
        // rings, then sweep there. It does not use the operator's attempts.
        if let Some(rings) = RingReading::from_result(&result) {
            check_for_rings = false;
            match coarse_focus_from_rings(config, ctx, progress_callback, pause, rings).await {
                CoarseFocus::Moved { position } => sweep_center = Some(position),
                CoarseFocus::NotFollowed => {}
                CoarseFocus::Ended(result) => return result,
            }
            continue;
        }
        // Focus beyond the sweep: sweep again around the edge that measured
        // best, so a focuser knocked far off focus walks back to it.
        let recenter_at = result
            .data
            .as_ref()
            .and_then(|data| data.get(AF_RECENTER_AT_KEY))
            .and_then(serde_json::Value::as_i64)
            .and_then(|position| i32::try_from(position).ok());
        if let Some(edge) = recenter_at.filter(|_| recenters < MAX_AF_RECENTERS) {
            recenters += 1;
            sweep_center = Some(edge);
            tracing::warn!(
                "Autofocus: focus lies beyond the sweep; sweeping again around {}",
                edge
            );
            if let Some(cb) = progress_callback {
                cb(
                    0.0,
                    &AutofocusProgress::FocusBeyondSweep { sweep_center: edge },
                );
            }
            continue;
        }
        if attempt >= attempts {
            return result;
        }
        if let Some(cb) = progress_callback {
            cb(0.0, &AutofocusProgress::AttemptFailed { attempt, attempts });
        }
        tracing::warn!(
            "Autofocus attempt {}/{} failed; starting the next configured attempt",
            attempt,
            attempts
        );
        attempt += 1;
    }
}

/// Re-send the sweep's last point with every measured point marked by whether
/// the fit uses it, so the graph and the points table gray out the points left
/// out and say why.
fn publish_screened_points(
    progress_callback: AutofocusProgressSink<'_>,
    last_sweep: Option<&SweepSnapshot>,
    measured: &[crate::autofocus::FocusDataPoint],
    rejected: &[crate::autofocus::RejectedFocusPoint],
) {
    let (Some(cb), Some(last)) = (progress_callback, last_sweep) else {
        return;
    };
    let mut sweep = last.clone();
    sweep.vcurve_points = measured
        .iter()
        .map(|point| SweepPoint {
            rejected: rejected
                .iter()
                .find(|r| r.position == point.position)
                .map(|why| why.reason.clone()),
            ..SweepPoint::used(point)
        })
        .collect();
    cb(92.0, &AutofocusProgress::PointsScreened(Box::new(sweep)));
}

/// The sweep edge with the lowest HFR when focus lies beyond the sweep: the
/// HFR still falls toward that edge, so the sweep did not bracket a minimum.
pub(crate) fn focus_beyond_sweep_edge(points: &[crate::autofocus::FocusDataPoint]) -> Option<i32> {
    if points.len() < 3 {
        return None;
    }
    let mut sorted: Vec<(i32, f64)> = points.iter().map(|p| (p.position, p.hfr)).collect();
    sorted.sort_by_key(|(position, _)| *position);
    let lowest = sorted
        .iter()
        .enumerate()
        .min_by(|a, b| a.1 .1.total_cmp(&b.1 .1))
        .map(|(index, _)| index)?;
    let last = sorted.len() - 1;
    if lowest == 0 && sorted[0].1 < sorted[1].1 {
        Some(sorted[0].0)
    } else if lowest == last && sorted[last].1 < sorted[last - 1].1 {
        Some(sorted[last].0)
    } else {
        None
    }
}

pub(crate) async fn move_autofocus_filter(
    ctx: &InstructionContext,
    filter_name: &str,
    target_position: i32,
    apply_offset: bool,
) -> Result<(), DeviceError> {
    let filterwheel_id = ctx
        .run
        .rig
        .filterwheel_id
        .as_deref()
        .filter(|id| !id.is_empty())
        .ok_or(DeviceError::NotConfigured {
            device: crate::device_ops::DeviceKind::FilterWheel,
        })?;
    let offset = if apply_offset {
        OffsetFilter::Named(filter_name)
    } else {
        OffsetFilter::None
    };
    // Cleanup still owns the wheel after a Stop, so the read-back does not
    // heed it.
    let change = FilterChange::new(
        WheelTarget::Position(target_position),
        WheelArrival::VerifiedAfter(Duration::from_secs(DEFAULT_FILTER_WHEEL_TIMEOUT_SECS)),
    )
    .with_offset(offset);
    match change_filter(ctx, filterwheel_id, change).await {
        Ok(_) => Ok(()),
        Err(FilterChangeError::Move(failure)) => {
            Err(failure.into_error().context("filter move command failed"))
        }
        Err(FilterChangeError::Offset { error, .. }) => Err(error.context("focus offset failed")),
        Err(FilterChangeError::Arrival(error)) => Err(error),
        Err(other @ FilterChangeError::SlotName { .. }) => {
            Err(DeviceError::Failed(other.to_string()))
        }
    }
}

/// How long the autofocus cleanup watches a restarted guider that held its
/// star without settling, for it to settle at the restart's bar.
const GUIDING_RESUME_DEADLINE: Duration = Duration::from_secs(120);
const GUIDING_RESUME_POLL_INTERVAL: Duration = Duration::from_secs(2);

/// How far above the guide RMS the run imaged at before the sweep the guider
/// may sit after it and still be guiding as before. PHD2's RMS over a short
/// window moves by a few tenths of a pixel between reads; a guider chasing a
/// lost star reads tens of pixels.
const GUIDING_AS_BEFORE_RMS_RATIO: f64 = 1.5;

/// Whether the guider guides again after the sweep: settled at the restart's
/// bar, or holding its star about as well as the run imaged with before the
/// sweep (`rms_before`, guide-camera pixels).
fn guiding_restored(
    status: &crate::device_ops::GuidingStatus,
    settle: crate::GuiderSettle,
    rms_before: Option<f64>,
) -> bool {
    if crate::executor::guiding_settled_for_restart(status, settle) {
        return true;
    }
    let as_before = rms_before
        .filter(|rms| rms.is_finite() && *rms > 0.0)
        .map(|rms| rms * GUIDING_AS_BEFORE_RMS_RATIO);
    status.is_guiding
        && status.rms_total > 0.0
        && as_before.is_some_and(|limit| status.rms_total <= limit)
}

/// Restart the guider autofocus stopped, and see that it is guiding again.
///
/// A guider that answers the restart settled is guiding again, and so is one
/// that holds its star about as well as before the sweep (`rms_before`): the
/// run was imaging at that RMS. One that does neither is polled until a
/// deadline. PHD2 reports Guiding while it chases a star it has lost at tens
/// of pixels, so reporting Guiding alone is not enough.
///
/// A guider that does not come back never fails the sweep or holds the run:
/// the operator is told, the run images unguided, and guiding is tried again
/// before a later light frame.
pub(crate) async fn resume_guiding_after_autofocus(
    ctx: &InstructionContext,
    result: InstructionResult,
    rms_before: Option<f64>,
) -> InstructionResult {
    // Guiding is restored only for a run that goes on. A stopped run's
    // cleanup leaves the guider stopped and says why.
    if ctx.cancellation_token.load(Ordering::Relaxed) {
        return leave_guiding_stopped_for_stopped_run(ctx, result).await;
    }
    // A fresh star: the autofocus run may have moved the field under the
    // guider's old lock position. It must measure up to the run's guide star.
    let reference = match &ctx.run.trigger_state {
        Some(state) => state.read().await.target.guide_star_reference,
        None => None,
    };
    // The run's restart bar, the same a flip restarts guiding at.
    let settle = ctx.restart_settle_or(crate::GuiderSettle::default()).await;
    match restart_guiding(
        &ctx.run.device_ops,
        crate::GuideStarFloor::relative_to(reference),
        settle,
    )
    .await
    {
        Ok(GuidingStarted::Settled) => {
            guiding_back(ctx.run.trigger_state.as_ref()).await;
            return result;
        }
        Ok(GuidingStarted::HeldWithoutSettling { note }) => {
            if let Some(event_tx) = &ctx.run.event_tx {
                let _ = event_tx.send(crate::executor::ExecutorEvent::Warning { message: note });
            }
            if let Ok(status) = ctx.run.device_ops.guider_get_status().await {
                if let Some(warning) =
                    settle_bar_warning(ctx.run.trigger_state.as_ref(), settle, &status).await
                {
                    tracing::warn!("{warning}");
                    if let Some(event_tx) = &ctx.run.event_tx {
                        let _ = event_tx
                            .send(crate::executor::ExecutorEvent::Warning { message: warning });
                    }
                }
            }
        }
        Err(error) => {
            continue_unguided_after_autofocus(
                ctx,
                format!("the guider could not be restarted: {}", error.message()),
            )
            .await;
            return result;
        }
    }
    let deadline = tokio::time::Instant::now() + GUIDING_RESUME_DEADLINE;
    let mut last_seen: crate::device_ops::DeviceResult<crate::GuidingStatus>;
    loop {
        last_seen = ctx.run.device_ops.guider_get_status().await;
        if let Ok(status) = &last_seen {
            if guiding_restored(status, settle, rms_before) {
                guiding_back(ctx.run.trigger_state.as_ref()).await;
                return result;
            }
        }
        if tokio::time::Instant::now() >= deadline {
            break;
        }
        // A Stop ends the wait, and the guider started for a run that is now
        // ending is stopped again.
        if ctx.cancellation_token.load(Ordering::Relaxed) {
            if let Err(error) = ctx
                .run
                .device_ops
                .guider_stop_for(crate::GuidingStopReason::RunStopped)
                .await
            {
                tracing::warn!("Autofocus cleanup could not stop the guider: {error}");
            }
            return leave_guiding_stopped_for_stopped_run(ctx, result).await;
        }
        sleep(GUIDING_RESUME_POLL_INTERVAL).await;
    }
    let problem = match last_seen {
        Ok(status) if status.is_guiding => {
            let before = match rms_before.filter(|rms| rms.is_finite() && *rms > 0.0) {
                Some(rms) => format!(" (it was {rms:.1} px before the sweep)"),
                None => String::new(),
            };
            format!(
                "the guider reports guiding at RMS {:.1} px{before} and did not settle within {} s",
                status.rms_total,
                GUIDING_RESUME_DEADLINE.as_secs()
            )
        }
        Ok(_) => "the guider accepted the restart but is not guiding".to_string(),
        Err(error) => format!("the guider's status could not be read: {error}"),
    };
    continue_unguided_after_autofocus(ctx, problem).await;
    result
}

/// The run is stopping: the guider autofocus stopped stays stopped, the
/// run's guiding is disarmed, and the guider's status says the run stopped.
async fn leave_guiding_stopped_for_stopped_run(
    ctx: &InstructionContext,
    result: InstructionResult,
) -> InstructionResult {
    tracing::info!("Autofocus cleanup leaves guiding stopped: the run is stopping");
    ctx.run
        .device_ops
        .guider_note_stop_reason(Some(crate::GuidingStopReason::RunStopped))
        .await;
    if let Some(trigger_state) = &ctx.run.trigger_state {
        trigger_state.write().await.set_guiding_enabled(false);
    }
    result
}

/// Guiding did not come back after the sweep: tell the operator and carry on
/// unguided, as after a recenter ([`continue_unguided`]). The unguided state
/// skips dithers, tries guiding again before a later light frame, and is
/// armed again as soon as the guider is seen guiding.
async fn continue_unguided_after_autofocus(ctx: &InstructionContext, problem: String) {
    continue_unguided(&ctx.run.device_ops, ctx.run.trigger_state.as_ref()).await;
    ctx.notify_quality_problem_continuing(
        "Autofocus",
        &format!(
            "Guiding did not come back after autofocus: {problem}. Imaging continues \
             unguided; guiding is tried again every {} min.",
            crate::instructions::guiding::UNGUIDED_RETRY_INTERVAL.as_secs() / 60
        ),
    );
}

pub(crate) fn append_autofocus_cleanup_failure(
    mut result: InstructionResult,
    failure: String,
) -> InstructionResult {
    let prior = result
        .message
        .take()
        .unwrap_or_else(|| "Autofocus did not complete".to_string());
    result.status = NodeStatus::Failure;
    result.message = Some(format!("{}; CRITICAL CLEANUP FAILURE: {}", prior, failure));
    result
}

pub(crate) fn validate_autofocus_config(config: &AutofocusConfig) -> Result<(), String> {
    if !config.exposure_duration.is_finite() || config.exposure_duration <= 0.0 {
        return Err("Autofocus exposure duration must be finite and positive".to_string());
    }
    if !config.max_duration_secs.is_finite() || config.max_duration_secs <= 0.0 {
        return Err("Autofocus maximum duration must be finite and positive".to_string());
    }
    if config.step_size <= 0 {
        return Err("Autofocus step size must be positive".to_string());
    }
    if !(1..=50).contains(&config.steps_out) {
        return Err("Autofocus steps out must be between 1 and 50".to_string());
    }
    if !(1..=10).contains(&config.number_of_attempts) {
        return Err("Autofocus attempt count must be between 1 and 10".to_string());
    }
    if !(1..=20).contains(&config.exposures_per_point) {
        return Err("Autofocus exposures per point must be between 1 and 20".to_string());
    }
    if !config.r_squared_threshold.is_finite() || !(0.0..=1.0).contains(&config.r_squared_threshold)
    {
        return Err("Autofocus R² threshold must be between 0 and 1".to_string());
    }
    if !config.outer_crop_ratio.is_finite()
        || !config.inner_crop_ratio.is_finite()
        || config.outer_crop_ratio <= 0.0
        || config.outer_crop_ratio > 1.0
        || config.inner_crop_ratio < 0.0
        || config.inner_crop_ratio >= config.outer_crop_ratio
    {
        return Err("Autofocus crop ratios must satisfy 0 <= inner < outer <= 1".to_string());
    }
    if config.focuser_settle_time_ms > 10_000 {
        return Err("Autofocus focuser settle time cannot exceed 10000 ms".to_string());
    }
    if config.backlash_compensation < 0 || config.backlash_out_compensation < 0 {
        return Err("Autofocus backlash values cannot be negative".to_string());
    }
    if config.gain.is_some_and(|gain| gain < 0) || config.offset.is_some_and(|offset| offset < 0) {
        return Err("Autofocus gain and offset cannot be negative".to_string());
    }
    for (filter_name, filter_config) in &config.filter_settings {
        if filter_name.trim().is_empty() {
            return Err("Autofocus per-filter settings contain an empty filter name".to_string());
        }
        if filter_config
            .af_exposure_time
            .is_some_and(|exposure| !exposure.is_finite() || exposure <= 0.0)
        {
            return Err(format!(
                "Autofocus exposure override for filter \"{}\" must be finite and positive",
                filter_name
            ));
        }
        if filter_config.gain.is_some_and(|gain| gain < 0)
            || filter_config.offset.is_some_and(|offset| offset < 0)
        {
            return Err(format!(
                "Autofocus gain and offset overrides for filter \"{}\" cannot be negative",
                filter_name
            ));
        }
    }
    Ok(())
}

#[cfg(test)]
pub(crate) async fn execute_autofocus_once(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
    progress_callback: AutofocusProgressSink<'_>,
    pause: &crate::node::context::PauseGate,
) -> InstructionResult {
    execute_autofocus_sweep_around(config, ctx, progress_callback, pause, None, false).await
}

/// One autofocus sweep, centered on `sweep_center` or, when `None`, on where
/// the focuser is. A failure returns the focuser to where it was.
///
/// With `check_for_rings`, a first point with too few stars to measure is
/// searched for out-of-focus rings, and a sweep that finds them stops there:
/// its failure carries the [`RingReading`] for coarse focus.
pub(crate) async fn execute_autofocus_sweep_around(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
    progress_callback: AutofocusProgressSink<'_>,
    pause: &crate::node::context::PauseGate,
    sweep_center: Option<i32>,
    check_for_rings: bool,
) -> InstructionResult {
    let camera_id = match ctx.camera_id() {
        Ok(id) => id.to_string(),
        Err(e) => return e,
    };
    let focuser_id = match ctx.focuser_id() {
        Ok(id) => id.to_string(),
        Err(e) => return e,
    };

    tracing::info!(
        "Starting autofocus: {:?} method, {} steps, step size {}",
        config.method,
        config.steps_out,
        config.step_size
    );

    if let Some(result) = ctx.check_canceled() {
        return result;
    }

    if let Some(cb) = progress_callback {
        cb(0.0, &AutofocusProgress::Starting);
    }

    // Sweep positions are calculated from the current position outward;
    // failing the read here is fatal because the alternative is to sweep
    // from a guessed origin and land somewhere unrelated to focus.
    tracing::debug!("Getting focuser position for focuser_id: {}", focuser_id);
    let current_position = match ctx.run.device_ops.focuser_get_position(&focuser_id).await {
        Ok(pos) => pos,
        Err(e) => {
            tracing::error!("Autofocus failed: Could not get focuser position: {}", e);
            return InstructionResult::failure(format!("Failed to get focuser position: {}", e))
                .caused_by(&e);
        }
    };

    tracing::info!("Current focuser position: {}", current_position);

    let af_timeout = Duration::from_secs_f64(config.max_duration_secs);
    let af_start_time = tokio::time::Instant::now();
    let autofocus_operation = async {
        let af_config: crate::autofocus::AutofocusConfig = config.into();

        let af_engine = crate::autofocus::VCurveAutofocus::new(af_config.clone());
        // The move down to the sweep start overshoots and comes back up by
        // the same figure, and margin, that sizes the final run-up. Using the
        // operator's figure alone left a measured backlash out of it, and a
        // dead band wider than one step then swallowed the first upward sweep
        // moves: two "different" points measured at one optical position.
        let approach_in = resolve_run_up(
            config.backlash_compensation,
            config.measured_backlash_in,
            config.step_size,
        )
        .0
        .unwrap_or(0);
        let backlash = crate::autofocus::BacklashCompensation::new_directional(
            approach_in,
            af_config.backlash_out_compensation,
        );

        let positions = af_engine.calculate_positions(sweep_center.unwrap_or(current_position));
        let total_points = positions.len();
        let start_position = positions[0];

        let mut focus_data: Vec<crate::autofocus::FocusDataPoint> =
            Vec::with_capacity(total_points);
        // The last point's progress, re-sent with the screen's verdict on every
        // point once the sweep is measured.
        let mut last_measured: Option<AutofocusProgress> = None;

        if let Some(cb) = progress_callback {
            cb(
                5.0,
                &AutofocusProgress::MovingToStart {
                    position: start_position,
                },
            );
        }

        if backlash.is_needed(current_position, start_position) {
            let (intermediate, final_pos) =
                backlash.calculate_approach(current_position, start_position);

            if let Some(overshoot) = intermediate {
                tracing::info!(
                    "Applying backlash compensation: {} -> {} -> {}",
                    current_position,
                    overshoot,
                    final_pos
                );

                if let Err(e) = ctx
                    .run
                    .device_ops
                    .focuser_move_to(&focuser_id, overshoot)
                    .await
                {
                    return InstructionResult::failure(format!(
                        "Failed to move focuser (backlash): {}",
                        e
                    ))
                    .caused_by(&e);
                }
                if let Err(e) =
                    wait_for_focuser_idle(&focuser_id, ctx, Duration::from_secs(120)).await
                {
                    return InstructionResult::failure(e.to_string()).caused_by(&e);
                }
            }

            if let Err(e) = ctx
                .run
                .device_ops
                .focuser_move_to(&focuser_id, final_pos)
                .await
            {
                return InstructionResult::failure(format!("Failed to move focuser: {}", e))
                    .caused_by(&e);
            }
        } else {
            tracing::info!("Moving to start position: {}", start_position);
            if let Err(e) = ctx
                .run
                .device_ops
                .focuser_move_to(&focuser_id, start_position)
                .await
            {
                return InstructionResult::failure(format!("Failed to move focuser: {}", e))
                    .caused_by(&e);
            }
        }

        if let Err(e) = wait_for_focuser_idle(&focuser_id, ctx, Duration::from_secs(300)).await {
            return InstructionResult::failure(e.to_string()).caused_by(&e);
        }
        if let Some(result) = wait_for_autofocus_settle(config, ctx).await {
            return result;
        }

        let (bin_x, bin_y) = match config.binning {
            Binning::One => (1, 1),
            Binning::Two => (2, 2),
            Binning::Three => (3, 3),
            Binning::Four => (4, 4),
        };

        // The minimum star count is `config.min_star_count` (default 10 from
        // `default_af_min_star_count`), so a user with a fast or dim setup can
        // lower it without patching the binary.
        let min_star_count: u32 = config.min_star_count.max(1);
        // 1.0 px² is the noise floor: a V-curve with smaller HFR variance is
        // indistinguishable from flat noise and the fit would extrapolate to
        // nonsense.
        const MIN_HFR_VARIANCE: f64 = 1.0;
        let mut low_star_count_warnings = 0;
        // Points whose frame was still trailed after one retake.
        let mut trailed_points = 0u32;
        // Time the operator spent holding the run paused mid-sweep. Excluded
        // from the autofocus deadline below: a Pause is not the focuser being
        // slow, and charging it to the budget would fail a sweep that was
        // healthy right up to the moment the operator stepped away.
        let mut paused_duration = Duration::ZERO;

        for point in 0..total_points {
            let working_elapsed = af_start_time.elapsed().saturating_sub(paused_duration);
            if working_elapsed > af_timeout {
                tracing::warn!(
                "Autofocus timed out after {:.0}s (limit: {:.0}s), returning focuser to original position",
                working_elapsed.as_secs_f64(),
                config.max_duration_secs,
            );
                return InstructionResult::failure(format!(
                    "Autofocus timed out after {:.0}s (max duration: {:.0}s)",
                    working_elapsed.as_secs_f64(),
                    config.max_duration_secs,
                ));
            }

            if let Some(result) = ctx.check_canceled() {
                return result;
            }

            // Honor an operator Pause between sample points. A V-curve sweep
            // is ~15 exposures plus focuser motion inside ONE instruction, so
            // the node-boundary check the tree does never sees a Pause pressed
            // during the sweep.
            if pause.is_paused() {
                let paused_at = tokio::time::Instant::now();
                if !pause.wait_while_paused(&ctx.cancellation_token).await {
                    return InstructionResult::canceled("Autofocus canceled while paused");
                }
                paused_duration += paused_at.elapsed();
            }

            let position = positions[point];

            // 10-90% covers the V-curve sample loop; the remaining 10% is the
            // final move + settle + curve fit, which is the noticeable wait the
            // user sees after the last sample is taken.
            // Why: point and total_points are usize bounded by sweep size (<=50 in UI);
            // lossless to f64.
            let point_progress = 10.0 + (point as f64 / total_points as f64 * 80.0);

            tracing::info!(
                "Focus point {}/{} at position {}",
                point + 1,
                total_points,
                position
            );
            if let Some(cb) = progress_callback {
                cb(
                    point_progress,
                    &AutofocusProgress::MovingToPoint {
                        point: point + 1,
                        total_points,
                        position,
                    },
                );
            }

            if let Err(e) = ctx
                .run
                .device_ops
                .focuser_move_to(&focuser_id, position)
                .await
            {
                return InstructionResult::failure(format!("Failed to move focuser: {}", e))
                    .caused_by(&e);
            }

            if let Err(e) = wait_for_focuser_idle(&focuser_id, ctx, Duration::from_secs(120)).await
            {
                return InstructionResult::failure(e.to_string()).caused_by(&e);
            }
            if let Some(result) = wait_for_autofocus_settle(config, ctx).await {
                return result;
            }

            let mut measurements = Vec::with_capacity(config.exposures_per_point as usize);
            // The first point's last frame, searched for out-of-focus rings.
            let mut first_point_frame = None;
            // A trailed frame is taken once more: a gust or an unguided drift
            // stretches the stars, and its HFR measures the trail, not focus.
            let mut retake_left = true;
            let mut sample = 0;
            while sample < config.exposures_per_point {
                if let Some(result) = ctx.check_canceled() {
                    return result;
                }
                // A failed frame is taken again under the run's camera retries,
                // as a light frame is: one bad download must not end the sweep.
                let image_data = match take_frame(
                    ctx,
                    CaptureSite::AutofocusSample,
                    crate::device_ops::ExposureRequest::new(&camera_id, config.exposure_duration)
                        .gain(config.gain)
                        .offset(config.offset)
                        .binning(bin_x, bin_y),
                    &format!("on autofocus point {}", point + 1),
                )
                .await
                {
                    Ok(data) => {
                        tracing::info!(
                            "[SEQ] Autofocus point {} sample {}/{} completed: {}x{} ({} pixels)",
                            point + 1,
                            sample + 1,
                            config.exposures_per_point,
                            data.width,
                            data.height,
                            data.data.len()
                        );
                        data
                    }
                    Err(FrameEnd::Failed(failure)) => {
                        return InstructionResult::failure(format!(
                            "Autofocus exposure failed: {failure}"
                        ))
                        .caused_by(&failure.error)
                    }
                    Err(FrameEnd::Canceled | FrameEnd::Stopped { .. }) => {
                        return ctx
                            .check_canceled()
                            .unwrap_or_else(|| InstructionResult::canceled("Operation canceled"))
                    }
                };
                let detected = ctx.run.device_ops.detected_stars(&image_data).await;
                let measurement = calculate_hfr_with_crops(
                    &image_data,
                    config.outer_crop_ratio,
                    config.inner_crop_ratio,
                    config.use_brightest_n_stars,
                    detected.as_deref().map(Vec::as_slice),
                );
                if let Some(eccentricity) = measurement
                    .trail_eccentricity
                    .filter(|eccentricity| *eccentricity > AF_MAX_ECCENTRICITY)
                {
                    if std::mem::take(&mut retake_left) {
                        tracing::warn!(
                            "Autofocus point {} at {}: stars trailed (median eccentricity \
                             {:.2}); taking it again",
                            point + 1,
                            position,
                            eccentricity
                        );
                        continue;
                    }
                    tracing::warn!(
                        "Autofocus point {} at {}: stars still trailed (median eccentricity \
                         {:.2}); the point is measured on its round stars",
                        point + 1,
                        position,
                        eccentricity
                    );
                    trailed_points += 1;
                }
                measurements.push(measurement);
                sample += 1;
                if check_for_rings && point == 0 {
                    first_point_frame = Some(image_data);
                }
            }
            measurements.sort_by(|a, b| {
                a.hfr
                    .unwrap_or(f64::INFINITY)
                    .total_cmp(&b.hfr.unwrap_or(f64::INFINITY))
            });
            let measurement = measurements.swap_remove(measurements.len() / 2);

            tracing::info!(
                "Position {} HFR: {}, Stars: {} detected, {} without a usable HFR",
                position,
                measurement
                    .hfr
                    .map_or_else(|| "none".to_string(), |h| format!("{h:.2}")),
                measurement.star_count,
                measurement.unmeasurable_star_count
            );

            let unmeasured = measurement.star_count < min_star_count || measurement.hfr.is_none();
            if let Some(frame) = first_point_frame {
                if let Some(diameter_px) = rings_in_place_of_stars(&frame, !unmeasured).await {
                    tracing::warn!(
                        "Autofocus point 1 at {}: the stars are rings {:.0} px across",
                        position,
                        diameter_px
                    );
                    return RingReading {
                        position,
                        diameter_px,
                    }
                    .into_result();
                }
            }

            if measurement.star_count < min_star_count {
                low_star_count_warnings += 1;
                tracing::warn!(
                    "Low star count at position {}: {} stars (minimum: {})",
                    position,
                    measurement.star_count,
                    min_star_count
                );

                // >50% of sweep points failing star detection means seeing /
                // clouds / pointing has degraded so badly that no fit will be
                // meaningful; failing fast saves the user the rest of the sweep
                // and a useless curve-fit error.
                if low_star_count_warnings > total_points / 2 {
                    return InstructionResult::failure(format!(
                    "Autofocus failed: Insufficient stars detected. Only {} stars found (minimum: {}). \
                     This may indicate clouds, poor seeing, or incorrect camera settings.",
                    measurement.star_count, min_star_count
                ));
                }
            }

            // A point with no measurable star says nothing about focus. It is
            // left out of the curve rather than given a stand-in HFR, which
            // would sit below the real HFR of a strongly defocused wing.
            let Some(point_hfr) = measurement.hfr else {
                tracing::warn!(
                    "No star could be measured at position {}; the point is left out of the curve",
                    position
                );
                continue;
            };

            focus_data.push(crate::autofocus::FocusDataPoint {
                position,
                hfr: point_hfr,
                fwhm: None,
                star_count: measurement.star_count,
            });

            let sweep = SweepSnapshot {
                point: point + 1,
                total_points,
                hfr: point_hfr,
                star_count: measurement.star_count,
                focus_range: FocusRange {
                    min: positions[0],
                    max: positions[total_points - 1],
                },
                vcurve_points: focus_data.iter().map(SweepPoint::used).collect(),
                star_crops: measurement.star_crops,
            };
            let measured = AutofocusProgress::PointMeasured(Box::new(sweep));
            if let Some(cb) = progress_callback {
                cb(point_progress, &measured);
            }
            last_measured = Some(measured);
        }

        if let Some(cb) = progress_callback {
            cb(92.0, &AutofocusProgress::Validating);
        }

        // Far from focus a frame can find a few specks of donut stars and read
        // a falsely low HFR. Those points come out before anything reads the
        // curve, so neither the flatness check, the edge check nor the fit
        // sees a W.
        let measured = focus_data;
        let (focus_data, screened_out) = crate::autofocus::screen_defocus_dropouts(&measured);
        if !screened_out.is_empty() {
            publish_screened_points(
                progress_callback,
                last_measured.as_ref().and_then(AutofocusProgress::sweep),
                &measured,
                &screened_out,
            );
        }

        // A flat HFR curve (variance < MIN_HFR_VARIANCE) is not a V-curve to fit
        // — it usually means clouds rolled in, the focuser is far outside the
        // critical zone, or the sensor is misreporting. Fitting anyway would
        // produce a meaningless "best focus" position.
        let hfr_values: Vec<f64> = focus_data.iter().map(|point| point.hfr).collect();
        let min_hfr = hfr_values.iter().cloned().fold(f64::INFINITY, f64::min);
        let max_hfr = hfr_values.iter().cloned().fold(f64::NEG_INFINITY, f64::max);
        let hfr_variance = max_hfr - min_hfr;

        tracing::info!(
            "HFR variance: {:.2} (min: {:.2}, max: {:.2})",
            hfr_variance,
            min_hfr,
            max_hfr
        );

        if hfr_variance < MIN_HFR_VARIANCE {
            return InstructionResult::failure(format!(
            "Autofocus failed: No valid V-curve detected. HFR variance is only {:.2} (minimum: {:.1}). \
             The HFR is not changing with focus position, which may indicate: \
             - Clouds or obstructions blocking the sky \
             - Hot pixels being detected instead of real stars \
             - Focus range is too narrow or too far from true focus \
             - Camera is not properly connected or imaging",
            hfr_variance, MIN_HFR_VARIANCE
        ));
        }

        if let Some(edge) = focus_beyond_sweep_edge(&focus_data) {
            let mut result = InstructionResult::failure(format!(
                "Autofocus did not bracket focus: the lowest HFR was at the sweep's edge, \
                 position {edge}"
            ));
            // The next sweep reaches half its span beyond that edge, with the
            // edge itself still inside it.
            let center = sweep_center.unwrap_or(current_position);
            let next_center = edge + (edge - center) / 2;
            result.data = Some(Box::new(
                serde_json::json!({ AF_RECENTER_AT_KEY: next_center }),
            ));
            return result;
        }

        let af_result = match af_engine.find_best_focus(focus_data) {
            Ok(mut result) => {
                if !result.rejected_points.is_empty() {
                    let mut all = screened_out.clone();
                    all.extend(result.rejected_points.iter().cloned());
                    publish_screened_points(
                        progress_callback,
                        last_measured.as_ref().and_then(AutofocusProgress::sweep),
                        &measured,
                        &all,
                    );
                }
                result.rejected_points.splice(0..0, screened_out);
                result.temperature_celsius = ctx
                    .run
                    .device_ops
                    .focuser_get_temperature(&focuser_id)
                    .await
                    .ok()
                    .flatten();
                result
            }
            Err(e) => {
                tracing::warn!(
                "Autofocus curve fit failed ({}); shared attempt cleanup will restore position {}",
                e, current_position
            );
                return InstructionResult::failure(format!(
                    "Autofocus curve fitting failed: {}",
                    e
                ));
            }
        };

        // Clamp the fitted best-focus position to the swept range. The parabolic
        // and hyperbolic fits return the analytic vertex, which for a poor-quality
        // (low-R²) curve can land far outside the sampled bracket — an
        // extrapolation that is by definition untrustworthy and, on a permissive
        // driver, would drive the focuser wildly out of position. A vertex outside
        // the bracket means true focus was not bracketed; clamping bounds the move
        // to the sampled window (worst case: a sweep endpoint near where we
        // started) instead of an arbitrary extrapolated step.
        let sweep_lo = positions[0].min(positions[total_points - 1]);
        let sweep_hi = positions[0].max(positions[total_points - 1]);
        let best_position = {
            let raw = af_result.best_position;
            let clamped = raw.clamp(sweep_lo, sweep_hi);
            if clamped != raw {
                tracing::warn!(
                    "Autofocus best-focus vertex {} fell outside the swept range [{}, {}]; \
                 clamping to {}. The curve minimum was an extrapolation (poor fit) — \
                 true focus may lie outside the sweep window.",
                    raw,
                    sweep_lo,
                    sweep_hi,
                    clamped
                );
            }
            clamped
        };
        let best_hfr = af_result.best_hfr;
        let r_squared = af_result.curve_fit_quality;

        // The configured R² value is a real acceptance threshold, not a cosmetic
        // warning. Shared attempt cleanup restores the pre-run position before a
        // retry or terminal failure is returned.
        if r_squared < config.r_squared_threshold {
            tracing::warn!(
                "Low curve fit quality: R²={:.3} (required: {:.3}); returning to original position",
                r_squared,
                config.r_squared_threshold
            );
            return InstructionResult::failure(format!(
                "Autofocus curve fit R² {:.3} is below the configured threshold {:.3}",
                r_squared, config.r_squared_threshold
            ));
        }

        tracing::info!(
            "Best focus at position {}, HFR: {:.2}, R²: {:.3}",
            best_position,
            best_hfr,
            r_squared
        );

        if let Some(cb) = progress_callback {
            cb(
                95.0,
                &AutofocusProgress::MovingToBestFocus {
                    position: best_position,
                },
            );
        }

        // EVERY sweep point is measured while moving UP: `calculate_positions`
        // starts at `start - steps_out * step_size` and steps outward. So the
        // fitted minimum is expressed in the "approached from below" frame, and
        // it is only true focus if the focuser arrives there the same way.
        //
        // The sweep always ends at its far extreme, so a direct move to best
        // focus arrives DOWNWARD — the opposite face of the gear's backlash.
        // Measured on the owner's ZWO EAF: the from-below optimum is 6620
        // and the from-above optimum 6515, so landing from above leaves
        // the optics 105 steps out and the same commanded 6620 measures
        // HFR 5.60 instead of 2.94. The stars are visibly donut-shaped while
        // the curve and its reported HFR look perfect.
        //
        // So the final approach is ALWAYS a run-up from below, regardless of
        // travel direction and regardless of whether the operator has entered a
        // backlash figure. The run-up only has to EXCEED the mechanical
        // backlash; overshooting further costs one extra move and nothing else,
        // and it never leaves the span the sweep just traversed.
        let (run_up_from, run_up_source) = final_run_up_position(
            best_position,
            start_position,
            config.backlash_compensation,
            config.measured_backlash_in,
            config.step_size,
        );

        tracing::info!(
            "Final approach: run up from {} to {} so focus is reached moving in the \
             same direction the sweep measured it, sized from {}",
            run_up_from,
            best_position,
            run_up_source.label()
        );

        if let Err(e) = ctx
            .run
            .device_ops
            .focuser_move_to(&focuser_id, run_up_from)
            .await
        {
            return InstructionResult::failure(format!(
                "Failed to move focuser (final run-up): {}",
                e
            ))
            .caused_by(&e);
        }
        if let Err(e) = wait_for_focuser_idle(&focuser_id, ctx, Duration::from_secs(120)).await {
            return InstructionResult::failure(e.to_string()).caused_by(&e);
        }

        if let Err(e) = ctx
            .run
            .device_ops
            .focuser_move_to(&focuser_id, best_position)
            .await
        {
            return InstructionResult::failure(format!("Failed to move to best focus: {}", e))
                .caused_by(&e);
        }

        if let Err(e) = wait_for_focuser_idle(&focuser_id, ctx, Duration::from_secs(120)).await {
            return InstructionResult::failure(format!("Failed to settle at best focus: {}", e))
                .caused_by(&e);
        }
        if let Some(result) = wait_for_autofocus_settle(config, ctx).await {
            return result;
        }

        // Measure what we ACTUALLY landed on, and report that.
        //
        // `best_hfr` is the fitted curve's predicted minimum — a property of the
        // model, not of the focuser's final state. Reporting it as the outcome
        // is how a run that left the stars visibly donut-shaped still announced
        // a near-perfect curve: nothing ever looked through the telescope after
        // the final move. One frame closes that gap, and it is the only number
        // here an operator can check against their own screen.
        let verified_hfr = {
            let exposure_result = take_frame(
                ctx,
                CaptureSite::AutofocusVerify,
                crate::device_ops::ExposureRequest::new(&camera_id, config.exposure_duration)
                    .gain(config.gain)
                    .offset(config.offset)
                    .binning(bin_x, bin_y),
                "on the autofocus verify frame",
            )
            .await;
            match exposure_result {
                Ok(image_data) => {
                    let detected = ctx.run.device_ops.detected_stars(&image_data).await;
                    let measurement = calculate_hfr_with_crops(
                        &image_data,
                        config.outer_crop_ratio,
                        config.inner_crop_ratio,
                        config.use_brightest_n_stars,
                        detected.as_deref().map(Vec::as_slice),
                    );
                    // A frame with too few stars to measure (cloud, a satellite
                    // trail swamping detection) returns the no-focus sentinel,
                    // which would read as a landing far worse than the curve
                    // and blame the focuser. It measures nothing, so the
                    // landing goes unverified, as with a failed exposure.
                    if measurement.star_count < config.min_star_count || measurement.hfr.is_none() {
                        tracing::warn!(
                            "Autofocus could not verify the landing: the frame at best focus \
                             has {} measurable stars, fewer than the {} the sweep required",
                            measurement.star_count,
                            config.min_star_count
                        );
                        None
                    } else {
                        measurement.hfr
                    }
                }
                // A failed verification frame is not a failed focus run: the
                // curve fit and the move both succeeded. Say the check could
                // not be made rather than discarding a good result.
                Err(e) => {
                    tracing::warn!("Autofocus could not verify the landing: {}", e);
                    None
                }
            }
        };

        // The landing is only trusted if it is within the configured tolerance
        // of what the curve promised. A landing materially worse than the fit
        // means the focuser did not end up where the curve was measured —
        // backlash, slip, or a focuser that ignored the command — and that is a
        // failure the operator must see, not a success with a quiet number.
        if let Some(measured) = verified_hfr {
            // `failure_hfr_tolerance_ratio` is borrowed as the landing
            // tolerance, but at or below 1 it means something else ("every
            // failure is unrecoverable", or a limit no noisy frame can meet)
            // and turned this check into "no worse than the best sample",
            // which a correct landing fails on noise alone. Such settings
            // fall back to the shipped ratio here.
            let tolerance = if config.failure_hfr_tolerance_ratio > 1.0 {
                config.failure_hfr_tolerance_ratio
            } else {
                crate::default_af_failure_hfr_tolerance_ratio()
            };
            if best_hfr > 0.0 && measured > best_hfr * tolerance {
                tracing::warn!(
                    "Autofocus landed at {} measuring HFR {:.2}, worse than the fitted {:.2} \
                     by more than the {:.2}x tolerance",
                    best_position,
                    measured,
                    best_hfr,
                    tolerance
                );
                return InstructionResult::failure(format!(
                    "Autofocus moved to {} {} {:.2}, \
                     against the curve's {:.2} (tolerance {:.2}x). The focuser did not end up \
                     where the curve was measured.",
                    best_position,
                    LANDING_VERIFICATION_FAILURE_PHRASE,
                    measured,
                    best_hfr,
                    tolerance
                ));
            }
        }

        let reported_hfr = verified_hfr.unwrap_or(best_hfr);
        let hfr_note = hfr_note(verified_hfr.is_some());

        if let Some(cb) = progress_callback {
            cb(
                100.0,
                &AutofocusProgress::Complete {
                    position: best_position,
                    hfr: reported_hfr,
                    hfr_measured: verified_hfr.is_some(),
                    r_squared,
                },
            );
        }

        InstructionResult {
            setback: None,
            cursor: None,
            status: NodeStatus::Success,
            message: Some(format!(
                "Autofocus complete: position {}, HFR {:.2} ({}), R² {:.3}{}",
                best_position,
                reported_hfr,
                hfr_note,
                r_squared,
                trailed_note(trailed_points)
            )),
            data: serde_json::to_value(&af_result).ok().map(Box::new),
            hfr_values: vec![reported_hfr],
            frames: Vec::new(),
        }
    };

    // One deadline encloses every move command, idle poll, mechanical settle,
    // camera exposure, curve fit, and final move. Point-boundary checks alone
    // cannot enforce the advertised limit when any one of those awaits hangs.
    let mut result = match tokio::time::timeout(af_timeout, autofocus_operation).await {
        Ok(result) => result,
        Err(_) => {
            tracing::warn!(
                "Autofocus timed out after {:.0}s (limit: {:.0}s), returning focuser to original position",
                af_start_time.elapsed().as_secs_f64(),
                config.max_duration_secs,
            );
            InstructionResult::failure(format!(
                "Autofocus timed out after {:.0}s (max duration: {:.0}s)",
                af_start_time.elapsed().as_secs_f64(),
                config.max_duration_secs,
            ))
        }
    };

    if matches!(result.status, NodeStatus::Failure | NodeStatus::Canceled) {
        // The origin goes back on the same face of the backlash a landing
        // uses. A failed run ends at or above the sweep, so a plain return
        // arrived moving down: on a focuser with backlash that is the full
        // dead band away from an origin the last successful run landed on
        // from below, while the result still said the origin was restored.
        let sweep_start = crate::autofocus::VCurveAutofocus::new(config.into())
            .calculate_positions(sweep_center.unwrap_or(current_position))
            .first()
            .copied()
            .unwrap_or(current_position);
        let (restore_run_up, _) = final_run_up_position(
            current_position,
            sweep_start,
            config.backlash_compensation,
            config.measured_backlash_in,
            config.step_size,
        );
        let restored =
            restore_autofocus_origin(&focuser_id, ctx, current_position, Some(restore_run_up))
                .await;
        if let Err(error) = &restored {
            tracing::error!(
                "Autofocus could not restore original position {}: {}",
                current_position,
                error
            );
            let prior = result
                .message
                .take()
                .unwrap_or_else(|| "Autofocus did not complete".to_string());
            result.message = Some(format!(
                "{}; CRITICAL: failed to restore original focuser position {}: {}",
                prior, current_position, error
            ));
            result = result.caused_by(error);
        }
        let mut metadata = match result.data.take().map(|data| *data) {
            Some(serde_json::Value::Object(object)) => object,
            _ => serde_json::Map::new(),
        };
        metadata.insert(
            "autofocus_origin_restored".to_string(),
            serde_json::Value::Bool(restored.is_ok()),
        );
        result.data = Some(Box::new(serde_json::Value::Object(metadata)));
    }

    result
}

/// Restore the pre-attempt focuser position before returning any failed or
/// canceled autofocus result. This deliberately ignores the sequence cancel
/// token: cleanup is still hardware work owned by the autofocus Future, and a
/// caller must not be told the run is terminal while the motor is moving.
///
/// `run_up_from`, when given, is visited first so the origin is reached
/// moving up; it must be below `original_position`.
pub(crate) async fn restore_autofocus_origin(
    focuser_id: &str,
    ctx: &InstructionContext,
    original_position: i32,
    run_up_from: Option<i32>,
) -> Result<(), DeviceError> {
    let mut errors = Vec::new();
    // A focuser that dropped during the restore makes the whole restore a
    // disconnect, so the run reconnects it.
    let mut lost = None;

    if let Err(error) = ctx.run.device_ops.focuser_halt(focuser_id).await {
        errors.push(format!("halt failed: {}", error));
        lost = lost.or(lost_device(&error));
    }
    if !wait_for_focuser_stop_after_halt(focuser_id, &ctx.run.device_ops, Duration::from_secs(10))
        .await
    {
        errors.push("motor did not stop within 10 seconds".to_string());
    }

    if let Some(run_up) = run_up_from.filter(|run_up| *run_up < original_position) {
        match ctx.run.device_ops.focuser_move_to(focuser_id, run_up).await {
            Ok(()) => {
                if !wait_for_focuser_stop_after_halt(
                    focuser_id,
                    &ctx.run.device_ops,
                    Duration::from_secs(120),
                )
                .await
                {
                    errors.push(format!(
                        "run-up move to {} did not settle within 120 seconds",
                        run_up
                    ));
                }
            }
            // Still try the return itself: the origin from the wrong side
            // is better than the focuser left wherever the run stopped.
            Err(error) => {
                errors.push(format!("run-up move to {} was rejected: {}", run_up, error));
                lost = lost.or(lost_device(&error));
            }
        }
    }

    match ctx
        .run
        .device_ops
        .focuser_move_to(focuser_id, original_position)
        .await
    {
        Ok(()) => {
            if !wait_for_focuser_stop_after_halt(
                focuser_id,
                &ctx.run.device_ops,
                Duration::from_secs(120),
            )
            .await
            {
                errors.push(format!(
                    "return move to {} did not settle within 120 seconds",
                    original_position
                ));
            }
        }
        Err(error) => {
            errors.push(format!(
                "return move to {} was rejected: {}",
                original_position, error
            ));
            lost = lost.or(lost_device(&error));
        }
    }

    if errors.is_empty() {
        return Ok(());
    }
    let message = errors.join("; ");
    Err(match lost {
        Some(device) => DeviceError::NotConnected { device, message },
        None => DeviceError::Failed(message),
    })
}

/// The device a failure says is gone, if it says so.
fn lost_device(error: &DeviceError) -> Option<crate::device_ops::DeviceKind> {
    match error {
        DeviceError::NotConnected { device, .. } => Some(*device),
        _ => None,
    }
}

pub(crate) async fn wait_for_autofocus_settle(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
) -> Option<InstructionResult> {
    let mut remaining = config.focuser_settle_time_ms;
    while remaining > 0 {
        if let Some(result) = ctx.check_canceled() {
            return Some(result);
        }
        let chunk = remaining.min(100);
        sleep(Duration::from_millis(chunk)).await;
        remaining -= chunk;
    }
    ctx.check_canceled()
}

/// The result's note on sweep points still trailed after their retake.
fn trailed_note(trailed_points: u32) -> String {
    match trailed_points {
        0 => String::new(),
        1 => "; 1 point had trailed stars".to_string(),
        n => format!("; {n} points had trailed stars"),
    }
}

/// Autofocus tolerates off-axis coma and mild unguided drift (ecc <= 0.85)
/// that still tracks focus cleanly, while excluding genuine mount trails. A
/// sweep frame whose median star is past it is trailed as a whole.
const AF_MAX_ECCENTRICITY: f64 = 0.85;

/// Enhanced HFR measurement with star crops for UI display
pub(crate) struct HfrMeasurementWithCrops {
    /// Median half-flux radius of the considered stars, `None` when no star
    /// in the crop could be measured.
    pub(crate) hfr: Option<f64>,
    /// Stars detected inside the configured crop, counted BEFORE the
    /// brightest-N cap is applied. Reporting the post-cap length instead
    /// makes every sweep point report the cap itself, which silently
    /// disarms `min_star_count` (both default to 10, so `10 < 10` is never
    /// true) and leaves the operator reading a constant where the sweep's
    /// most diagnostic number should be.
    pub(crate) star_count: u32,
    /// Of the stars actually considered for the median, how many had no
    /// usable (finite, positive) HFR and were left out of it.
    pub(crate) unmeasurable_star_count: u32,
    /// Median eccentricity of every star the frame's detection found, before
    /// the autofocus ceiling drops the trailed ones: how trailed the frame
    /// is. `None` when the frame's own detection was not available.
    pub(crate) trail_eccentricity: Option<f64>,
    /// Crops (80x80) of up to the 5 brightest stars.
    star_crops: Vec<StarCrop>,
}

/// Calculate HFR from image data, honoring the configured central crop and
/// brightest-star cap rather than merely transporting those settings.
///
/// `detected` is the device layer's detection of this frame with the default
/// configuration ([`crate::device_ops::FrameStoreOps::detected_stars`]). The
/// autofocus configuration differs from it only in its eccentricity ceiling,
/// which is applied after detection, so those stars are taken instead of
/// detecting the frame a second time.
pub(crate) fn calculate_hfr_with_crops(
    image: &ImageData,
    outer_crop_ratio: f64,
    inner_crop_ratio: f64,
    use_brightest_n_stars: u32,
    detected: Option<&[skotiq_imaging::DetectedStar]>,
) -> HfrMeasurementWithCrops {
    use base64::{engine::general_purpose::STANDARD as BASE64, Engine as _};
    use skotiq_imaging::{detect_stars_with_stats, extract_top_star_crops, StarDetectionConfig};

    // 1 channel = monochrome; raw imager output is treated as mono for HFR
    // regardless of Bayer pattern, because debayering before star detection
    // would smear PSFs and inflate HFR.
    let imaging_data =
        skotiq_imaging::ImageData::from_u16(image.width, image.height, 1, &image.data);

    let config = StarDetectionConfig {
        max_eccentricity: AF_MAX_ECCENTRICITY,
        ..StarDetectionConfig::default()
    };
    let trail_eccentricity = detected.and_then(|stars| {
        let mut eccentricities: Vec<f64> = stars
            .iter()
            .map(|star| star.eccentricity)
            .filter(|eccentricity| eccentricity.is_finite())
            .collect();
        eccentricities.sort_by(f64::total_cmp);
        eccentricities.get(eccentricities.len() / 2).copied()
    });
    let sources = match detected {
        Some(stars) => stars
            .iter()
            .filter(|star| star.eccentricity <= config.max_eccentricity)
            .cloned()
            .collect(),
        None => detect_stars_with_stats(&imaging_data, &config).sources,
    };

    let center_x = image.width as f64 / 2.0;
    let center_y = image.height as f64 / 2.0;
    let outer_half_width = image.width as f64 * outer_crop_ratio / 2.0;
    let outer_half_height = image.height as f64 * outer_crop_ratio / 2.0;
    let inner_half_width = image.width as f64 * inner_crop_ratio / 2.0;
    let inner_half_height = image.height as f64 * inner_crop_ratio / 2.0;

    // `sources` preserves brightness order at the caller's eccentricity ceiling.
    let mut eligible_stars: Vec<_> = sources
        .into_iter()
        .filter(|star| {
            let dx = (star.x - center_x).abs();
            let dy = (star.y - center_y).abs();
            let inside_outer = dx <= outer_half_width && dy <= outer_half_height;
            let inside_inner =
                inner_crop_ratio > 0.0 && dx < inner_half_width && dy < inner_half_height;
            inside_outer && !inside_inner
        })
        .collect();
    let star_count = eligible_stars.len() as u32;
    if use_brightest_n_stars > 0 {
        eligible_stars.truncate(use_brightest_n_stars as usize);
    }

    let considered = eligible_stars.len();
    // No upper bound: the detector measures a defocused donut whole, so a
    // far wing of a sweep reads 25-30 px and that is its real size. Capping
    // here would flatten the wing the curve fit relies on.
    let mut hfr_values: Vec<f64> = eligible_stars
        .iter()
        .map(|star| star.hfr)
        .filter(|hfr| hfr.is_finite() && *hfr > 0.0)
        .collect();
    let unmeasurable_star_count = considered.saturating_sub(hfr_values.len()) as u32;
    hfr_values.sort_by(f64::total_cmp);
    let hfr = (!hfr_values.is_empty()).then(|| hfr_values[hfr_values.len() / 2]);

    // 5 crops @ 80 px is the upper bound the autofocus UI displays; more
    // would saturate the operator's view and inflate the JSON payload sent
    // over the FRB bridge.
    let crops = extract_top_star_crops(&imaging_data, &eligible_stars, 5, 80);

    let star_crops: Vec<StarCrop> = crops
        .into_iter()
        .map(|crop| StarCrop {
            pixels_base64: BASE64.encode(&crop.pixels),
            width: crop.width,
            height: crop.height,
            hfr: crop.hfr,
            snr: crop.snr,
        })
        .collect();

    HfrMeasurementWithCrops {
        hfr,
        star_count,
        unmeasurable_star_count,
        trail_eccentricity,
        star_crops,
    }
}

#[cfg(test)]
mod final_approach_tests {
    use super::{final_run_up_position, RunUpSource};

    /// The owner's rig on 2026-09-14: sweep 6250..6850 (start 6250, 4 steps of
    /// 75), fit 6620, `af_backlash_in` 0, and no calibration stored yet. The
    /// EAF's backlash there measured ~105 steps that night, so the run-up has
    /// to clear that without knowing it. Landing straight down measured
    /// HFR 5.60; running up from below, 2.94.
    #[test]
    fn with_no_figure_at_all_it_falls_back_to_the_sweep_start() {
        let (run_up, source) = final_run_up_position(6620, 6250, 0, None, 75);
        assert!(
            run_up <= 6620 - 105,
            "run-up {} does not clear the 105-step backlash measured on the rig",
            run_up
        );
        assert_eq!(run_up, 6250, "should fall back to the sweep start");
        assert_eq!(source, RunUpSource::SweepStart);
    }

    /// Once that 105 steps has been measured, the run-up is sized from it and
    /// clears it by a margin instead of running all the way down the sweep —
    /// a shorter move to the same guaranteed side of the dead band.
    #[test]
    fn a_measured_backlash_sizes_the_run_up_and_clears_it_by_a_margin() {
        let (run_up, source) = final_run_up_position(6620, 6250, 0, Some(105), 75);

        assert_eq!(source, RunUpSource::Measured);
        assert!(
            run_up < 6620 - 105,
            "run-up {} must EXCEED the backlash, not equal it",
            run_up
        );
        // 105 + max(105/4, 75, 10) = 105 + 75.
        assert_eq!(run_up, 6440);
        assert!(
            run_up > 6250,
            "a known clearance should be a shorter move than the sweep start"
        );
    }

    /// The precedence rule: what the operator typed wins, and the measured
    /// figure is not allowed anywhere near it.
    #[test]
    fn an_operator_entered_figure_outranks_the_measured_one() {
        let (run_up, source) = final_run_up_position(6620, 6250, 200, Some(105), 75);

        assert_eq!(source, RunUpSource::OperatorEntered);
        // 200 + max(50, 75, 10) = 275, from their 200 — not from our 105.
        assert_eq!(run_up, 6345);
    }

    /// An operator-supplied backlash larger than the sweep still wins: the
    /// run-up goes below the sweep start rather than being clamped up to it.
    #[test]
    fn a_large_operator_backlash_overrides_the_sweep_start() {
        // 500 + max(125, 75, 10) = 625.
        let (run_up, source) = final_run_up_position(6620, 6250, 500, None, 75);
        assert_eq!(run_up, 5995);
        assert_eq!(source, RunUpSource::OperatorEntered);
    }

    /// "No measurable backlash" is a real calibration result, and it is not a
    /// figure to size a run-up from. The run-up falls back to the sweep start,
    /// which still lands from below — the direction correctness depends on.
    #[test]
    fn a_measured_zero_falls_back_rather_than_sizing_a_zero_run_up() {
        let (run_up, source) = final_run_up_position(6620, 6250, 0, Some(0), 75);
        assert_eq!(run_up, 6250);
        assert_eq!(source, RunUpSource::SweepStart);
        assert!(run_up < 6620, "the last move must still travel upward");
    }

    /// Always strictly below best focus, so the final leg always travels
    /// upward — the direction the sweep measured in.
    #[test]
    fn always_lands_moving_upward() {
        for (best, start, operator, measured, step) in [
            (6620, 6250, 0, None, 75),
            (6620, 6250, 0, Some(105), 75),
            (100, 100, 0, None, 1),
            (5000, 4000, 0, None, 0),
            (5000, 4000, 0, Some(1), 0),
            (0, 0, 0, None, 0),
        ] {
            let (run_up, _) = final_run_up_position(best, start, operator, measured, step);
            assert!(
                run_up < best || best == i32::MIN,
                "run_up {} must be below best {} so the last move goes up",
                run_up,
                best
            );
        }
    }

    /// A focuser with tiny steps still gets a real margin over its backlash
    /// rather than a one-step hair.
    #[test]
    fn a_tiny_step_size_still_yields_a_usable_margin() {
        let (run_up, _) = final_run_up_position(1000, 900, 0, Some(8), 1);
        // 8 + max(2, 1, 10) = 18.
        assert_eq!(run_up, 982);
    }

    /// A backlash-sized run-up near the bottom of travel must not command a
    /// position below zero that the sweep never visited: the driver refuses
    /// it, and a good sweep then ends as a failure.
    #[test]
    fn a_run_up_never_goes_below_travel_the_sweep_did_not_cover() {
        let (run_up, _) = final_run_up_position(60, 25, 0, Some(105), 75);
        assert!(
            run_up >= 0,
            "run-up to {} is below the focuser's travel",
            run_up
        );
        assert!(run_up < 60, "the last move must still travel upward");
    }

    /// A best focus at the very bottom of the sweep still gets a run-up; the
    /// sweep start alone would be a no-op move.
    #[test]
    fn best_at_the_sweep_floor_still_runs_up() {
        let (run_up, _) = final_run_up_position(6250, 6250, 0, None, 75);
        assert_eq!(run_up, 6175);
    }
}
