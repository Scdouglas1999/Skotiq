//! Changing the filter, with the filter's focus offset applied.

use super::*;

/// Default timeout for filter wheel change operations (in seconds)
pub(crate) const DEFAULT_FILTER_WHEEL_TIMEOUT_SECS: u64 = 120;

/// Seconds a ChangeFilter node is expected to take, covering the wheel move and
/// the focus offset that follows it. An estimate that only sizes the hold
/// message a waiter logs; a slow wheel keeps the claim rather than handing the
/// devices over mid-move.
const FILTER_CHANGE_EXPECTED_SECS: f64 = 30.0;

/// Execute filter change.
///
/// Takes the imaging-train claim for the whole move. The wheel is shared with
/// the capture loop and with trigger-fired actions that set their own filter,
/// and unarbitrated those collide in a way that looks like broken hardware:
/// an autofocus trigger waited out its full 120 s timeout for a position while
/// a healthy, idle wheel sat at the slot another caller had commanded.
pub async fn execute_filter_change(
    config: &FilterConfig,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> InstructionResult {
    let claim =
        match ImagingTrainClaimGuard::acquire(ctx, "a filter change", FILTER_CHANGE_EXPECTED_SECS)
            .await
        {
            Ok(claim) => claim,
            Err(cancelled) => return cancelled,
        };
    let result = execute_filter_change_holding_train(config, ctx, progress_callback).await;
    claim.release(ctx).await;
    result
}

async fn execute_filter_change_holding_train(
    config: &FilterConfig,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> InstructionResult {
    let fw_id = match ctx.filterwheel_id() {
        Ok(id) => id.to_string(),
        Err(e) => return e,
    };

    // A per-filter timeout serves slow wheels (many positions, motorized
    // covers) that need longer than the default.
    let timeout = Duration::from_secs(
        config
            .timeout_secs
            .map(u64::from)
            .unwrap_or(DEFAULT_FILTER_WHEEL_TIMEOUT_SECS),
    );

    tracing::info!(
        "Changing filter to: {} (timeout: {:?})",
        config.filter_name,
        timeout
    );

    if let Some(cb) = progress_callback {
        cb(0.0, format!("Changing to {}", config.filter_name));
    }

    let target = match config.filter_index {
        Some(index) => WheelTarget::Position(index),
        None => WheelTarget::Name(&config.filter_name),
    };
    if let Some(cb) = progress_callback {
        cb(
            30.0,
            match config.filter_index {
                Some(index) => format!("Moving to position {}", index),
                None => format!("Moving to {}", config.filter_name),
            },
        );
    }
    let change = FilterChange {
        progress: progress_callback,
        ..FilterChange::new(target, WheelArrival::EachAttempt(timeout))
            .with_offset(OffsetFilter::Named(&config.filter_name))
    };
    let position = match change_filter(ctx, &fw_id, change).await {
        Ok(position) => position,
        Err(error) => return error.into_failure("Filter change failed"),
    };
    if config.filter_index.is_some() {
        InstructionResult::success_with_message(format!("Changed to filter position: {}", position))
    } else {
        InstructionResult::success_with_message(format!(
            "Changed to filter: {} (pos {})",
            config.filter_name, position
        ))
    }
}

/// The slot a filter-wheel move is aimed at.
#[derive(Debug, Clone, Copy)]
pub(crate) enum WheelTarget<'a> {
    Position(i32),
    Name(&'a str),
}

/// How a filter change knows the wheel got to the slot.
#[derive(Debug, Clone, Copy)]
pub(crate) enum WheelArrival {
    /// The wheel accepting the command is the move.
    Accepted,
    /// Each attempt waits up to the bound for the wheel to read back at the
    /// slot, so a wheel that accepts the command and never arrives (stalled
    /// or jammed) is retried like any other fault.
    EachAttempt(Duration),
    /// After the move the position is read back until it matches, up to the
    /// bound. Not retried, and a Stop does not end it: a cleanup that owns the
    /// wheel after a Stop still confirms where it put it.
    VerifiedAfter(Duration),
}

/// Whose focus offset follows the move.
#[derive(Debug, Clone, Copy)]
pub(crate) enum OffsetFilter<'a> {
    None,
    Named(&'a str),
    /// The name the wheel gives the slot moved to, read only when focus
    /// offsets are configured.
    WheelSlotName,
}

/// What a focus offset that cannot be applied does to the change.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum OffsetFailure {
    Fails,
    /// Logged; the change counts. For captures that are not science (a solve
    /// or a focus run).
    Logged,
}

/// How many attempts the wheel command gets.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum WheelRetries {
    /// Transient faults are retried under the run's filter wheel retry budget.
    RunBudget,
    Once,
}

/// One filter change: where to, how arrival is known, and whose focus offset
/// follows.
#[derive(Clone, Copy)]
pub(crate) struct FilterChange<'a> {
    pub(crate) target: WheelTarget<'a>,
    pub(crate) arrival: WheelArrival,
    pub(crate) offset: OffsetFilter<'a>,
    pub(crate) offset_failure: OffsetFailure,
    pub(crate) retries: WheelRetries,
    pub(crate) progress: Option<&'a (dyn Fn(f64, String) + Send + Sync)>,
}

impl<'a> FilterChange<'a> {
    /// A move retried under the run's budget with no focus offset.
    pub(crate) fn new(target: WheelTarget<'a>, arrival: WheelArrival) -> Self {
        Self {
            target,
            arrival,
            offset: OffsetFilter::None,
            offset_failure: OffsetFailure::Fails,
            retries: WheelRetries::RunBudget,
            progress: None,
        }
    }

    pub(crate) fn with_offset(self, offset: OffsetFilter<'a>) -> Self {
        Self { offset, ..self }
    }
}

/// Why a filter change did not complete.
#[derive(Debug)]
pub(crate) enum FilterChangeError {
    /// The wheel command failed, after any retries.
    Move(DeviceFailure),
    /// The wheel did not read back at the slot after the move.
    Arrival(DeviceError),
    /// The slot's name, needed for its focus offset, could not be read.
    SlotName {
        message: String,
        cause: Option<DeviceError>,
    },
    Offset {
        filter: String,
        error: DeviceError,
    },
}

impl FilterChangeError {
    /// The device error behind the failure, when there is one.
    pub(crate) fn device_error(&self) -> Option<&DeviceError> {
        match self {
            Self::Move(failure) => Some(&failure.error),
            Self::Arrival(error) | Self::Offset { error, .. } => Some(error),
            Self::SlotName { cause, .. } => cause.as_ref(),
        }
    }

    /// An instruction failure with `message`, caused by this failure's device
    /// error.
    pub(crate) fn failure_with(&self, message: String) -> InstructionResult {
        let result = InstructionResult::failure(message);
        match self.device_error() {
            Some(error) => result.caused_by(error),
            None => result,
        }
    }

    /// The failure of an instruction, the wheel failures led by `what`.
    pub(crate) fn into_failure(self, what: &str) -> InstructionResult {
        match &self {
            Self::Move(_) | Self::Arrival(_) => self.failure_with(format!("{what}: {self}")),
            Self::SlotName { .. } | Self::Offset { .. } => self.failure_with(self.to_string()),
        }
    }
}

impl std::fmt::Display for FilterChangeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Move(failure) => write!(f, "{failure}"),
            Self::Arrival(error) => write!(f, "{error}"),
            Self::SlotName { message, .. } => write!(f, "{message}"),
            Self::Offset { filter, error } => {
                write!(f, "Focus offset failed for filter \"{filter}\": {error}")
            }
        }
    }
}

/// Move the filter wheel and apply the focus offset that follows, as
/// `change` says. Returns the slot the wheel was sent to.
pub(crate) async fn change_filter(
    ctx: &InstructionContext,
    fw_id: &str,
    change: FilterChange<'_>,
) -> Result<i32, FilterChangeError> {
    let each_attempt = match change.arrival {
        WheelArrival::EachAttempt(timeout) => Some(timeout),
        WheelArrival::Accepted | WheelArrival::VerifiedAfter(_) => None,
    };
    let position = match change.retries {
        WheelRetries::RunBudget => move_filter_wheel(ctx, fw_id, change.target, each_attempt)
            .await
            .map_err(FilterChangeError::Move)?,
        WheelRetries::Once => command_wheel(ctx, fw_id, change.target, each_attempt)
            .await
            .map_err(|error| FilterChangeError::Move(DeviceFailure { error, retries: 0 }))?,
    };
    if let WheelArrival::VerifiedAfter(timeout) = change.arrival {
        verify_wheel_position(ctx, fw_id, position, timeout)
            .await
            .map_err(FilterChangeError::Arrival)?;
    }

    let filter_name = match change.offset {
        OffsetFilter::None => return Ok(position),
        OffsetFilter::Named(name) => name.to_string(),
        OffsetFilter::WheelSlotName => match wheel_slot_name(ctx, fw_id, position).await? {
            Some(name) => name,
            None => return Ok(position),
        },
    };
    if let Err(error) = apply_filter_focus_offset(&filter_name, ctx, change.progress).await {
        match change.offset_failure {
            OffsetFailure::Fails => {
                return Err(FilterChangeError::Offset {
                    filter: filter_name,
                    error,
                })
            }
            OffsetFailure::Logged => tracing::warn!(
                "Focus offset for filter \"{}\" was not applied: {}",
                filter_name,
                error
            ),
        }
    }
    Ok(position)
}

/// The name the wheel gives `position`, for its focus offset. `None` when no
/// focus offsets are configured, so the names are not read.
async fn wheel_slot_name(
    ctx: &InstructionContext,
    fw_id: &str,
    position: i32,
) -> Result<Option<String>, FilterChangeError> {
    if ctx.run.rig.filter_focus_offsets.is_empty() {
        return Ok(None);
    }
    let names = match ctx.run.device_ops.filterwheel_get_names(fw_id).await {
        Ok(names) => names,
        Err(e) => {
            return Err(FilterChangeError::SlotName {
                message: format!("Failed to read filter names for focus offset lookup: {}", e),
                cause: Some(e),
            })
        }
    };
    if position < 0 {
        return Err(FilterChangeError::SlotName {
            message: format!(
                "Invalid negative filter position {} for focus offset lookup",
                position
            ),
            cause: None,
        });
    }
    match names.get(position as usize) {
        Some(name) => Ok(Some(name.clone())),
        None => Err(FilterChangeError::SlotName {
            message: format!(
                "Filter position {} has no configured filter name for focus offset lookup",
                position
            ),
            cause: None,
        }),
    }
}

/// One wheel command, waiting for arrival when `arrival_timeout` is set.
async fn command_wheel(
    ctx: &InstructionContext,
    fw_id: &str,
    target: WheelTarget<'_>,
    arrival_timeout: Option<Duration>,
) -> Result<i32, DeviceError> {
    let position = match target {
        WheelTarget::Position(index) => ctx
            .run
            .device_ops
            .filterwheel_set_position(fw_id, index)
            .await
            .map(|()| index),
        WheelTarget::Name(name) => {
            ctx.run
                .device_ops
                .filterwheel_set_filter_by_name(fw_id, name)
                .await
        }
    }?;
    if let Some(timeout) = arrival_timeout {
        wait_for_filterwheel_idle(fw_id, position, ctx, timeout).await?;
    }
    Ok(position)
}

/// Move the filter wheel, retrying transient faults under the run's filter
/// wheel retry budget. Returns the slot the wheel was sent to.
///
/// With `arrival_timeout` set the move counts only once the wheel reads back
/// at that slot. A Stop fails the move as [`DeviceError::Cancelled`].
async fn move_filter_wheel(
    ctx: &InstructionContext,
    fw_id: &str,
    target: WheelTarget<'_>,
    arrival_timeout: Option<Duration>,
) -> Result<i32, DeviceFailure> {
    let what = match target {
        WheelTarget::Position(index) => format!("moving to position {index}"),
        WheelTarget::Name(name) => format!("moving to {name}"),
    };
    let mut retries_done = 0u32;
    loop {
        let error = match command_wheel(ctx, fw_id, target, arrival_timeout).await {
            Ok(position) => return Ok(position),
            Err(error) => error,
        };
        match after_failed_attempt(ctx, RetriedDevice::FilterWheel, retries_done, error, &what)
            .await
        {
            RetryOutcome::Retry => retries_done += 1,
            RetryOutcome::GiveUp(failure) => return Err(failure),
            RetryOutcome::Cancelled => {
                return Err(DeviceFailure {
                    error: DeviceError::Cancelled("Operation cancelled".to_string()),
                    retries: retries_done,
                })
            }
        }
    }
}

/// Read the wheel back until it sits at `target_position`. A timeout says
/// where the wheel is, because a wheel idle at another caller's slot (an
/// arbitration fault) and a wheel that never moved (broken hardware) need
/// different fixes.
async fn verify_wheel_position(
    ctx: &InstructionContext,
    fw_id: &str,
    target_position: i32,
    timeout: Duration,
) -> Result<(), DeviceError> {
    let start = tokio::time::Instant::now();
    sleep(Duration::from_millis(100)).await;
    let mut last_observed: Option<i32> = None;
    loop {
        match ctx.run.device_ops.filterwheel_get_position(fw_id).await {
            Ok(position) if position == target_position => return Ok(()),
            Ok(position) => last_observed = Some(position),
            Err(error) => tracing::warn!(
                "Error verifying filter move to {}: {}",
                target_position,
                error
            ),
        }
        if start.elapsed() > timeout {
            return Err(DeviceError::Timeout(match last_observed {
                Some(observed) => format!(
                    "filter wheel did not reach position {} within {} seconds; it is sitting at \
                     position {} — something else moved it",
                    target_position,
                    timeout.as_secs(),
                    observed
                ),
                None => format!(
                    "filter wheel did not reach position {} within {} seconds and its position \
                     could not be read",
                    target_position,
                    timeout.as_secs()
                ),
            }));
        }
        sleep(Duration::from_millis(200)).await;
    }
}

/// The focus offset of [filter_name], in steps from the reference filter.
///
/// The reference and the offset rows are found by the filter-name rule
/// ([`skotiq_device::match_filter_slot`]), so a wheel reporting `"Luminance"`
/// or `"H-alpha"` finds offsets keyed by `"L"` or `"Ha"`. The reference is
/// listed first, so its own spelling is 0 even when it also has a row. A name
/// that could be several differently named filters (`"Ha"` with `"Ha 3nm"`
/// and `"Ha 7nm"`) is an error, not a guess.
pub(crate) fn known_filter_offset_from(
    reference: Option<&str>,
    offsets: &std::collections::HashMap<String, i32>,
    filter_name: &str,
) -> Result<i32, String> {
    let name = filter_name.trim();
    let reference = reference.map(str::trim).filter(|name| !name.is_empty());
    let mut rows: Vec<(&str, i32)> = offsets.iter().map(|(k, &v)| (k.as_str(), v)).collect();
    rows.sort_unstable();
    if let Some(reference) = reference {
        rows.insert(0, (reference, 0));
    }
    let names: Vec<&str> = rows.iter().map(|&(k, _)| k).collect();
    match skotiq_device::match_filter_slot(&names, name) {
        skotiq_device::FilterSlotMatch::Slot(row) => return Ok(rows[row].1),
        skotiq_device::FilterSlotMatch::Ambiguous(matched) => {
            let matched: Vec<&str> = matched.iter().map(|&row| names[row].trim()).collect();
            return Err(format!(
                "filter \"{name}\" matches multiple focus offsets ({}); name the exact filter",
                matched.join(", ")
            ));
        }
        skotiq_device::FilterSlotMatch::Missing => {}
    }
    if offsets.is_empty() && reference.is_none() {
        return Ok(0);
    }
    let from = reference.unwrap_or("its reference");
    Err(format!(
        "filter \"{name}\" has no focus offset from {from}. Add the offset, or autofocus will not treat this filter as the reference"
    ))
}

/// The focus offset of [filter_name], in steps from the reference filter.
///
/// The reference filter is 0 even when it has no row. A filter with a row
/// uses that row. A filter with neither, while an offset table or a
/// reference is configured, is unknown: it is not 0. Treating a missing row
/// as the reference is what focused Ha at an L autofocus (IC 405, offsets
/// referenced to Ha, no L offset). With no table and no reference, there is
/// nothing to apply and the offset is 0.
pub(crate) fn known_filter_offset(
    rig: &crate::instructions::context::RunRig,
    filter_name: &str,
) -> Result<i32, String> {
    known_filter_offset_from(
        rig.filter_focus_reference.as_deref(),
        &rig.filter_focus_offsets,
        filter_name,
    )
}

/// Apply the focus offset configured for a given filter after a filter change.
///
/// Moves the focuser by the difference between this filter's offset and the
/// one already embodied. No focuser, or an offset already embodied, is a
/// no-op. An unknown offset is an error and does not move the focuser.
pub(crate) async fn apply_filter_focus_offset(
    filter_name: &str,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> Result<(), DeviceError> {
    if ctx.run.rig.focuser_id.as_deref().is_none_or(str::is_empty) {
        return Ok(());
    }

    // Offsets are steps from the reference filter. An unknown filter is not
    // the reference: moving it by 0 would leave it at whatever focus the
    // last filter found.
    let offset_new = match known_filter_offset(&ctx.run.rig, filter_name) {
        Ok(offset) => offset,
        Err(reason) => return Err(DeviceError::Failed(reason)),
    };

    apply_focus_offset_value(filter_name, offset_new, ctx, progress_callback).await
}

/// Move the focuser from the currently embodied filter offset to `offset_new`,
/// wait for motion to finish, verify the final position, and record the new
/// embodied offset in trigger state. No-op when there is no focuser or when
/// `offset_new` is already embodied.
pub(crate) async fn apply_focus_offset_value(
    filter_name: &str,
    offset_new: i32,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> Result<(), DeviceError> {
    let focuser_id = match ctx.run.rig.focuser_id.as_deref() {
        Some(id) if !id.is_empty() => id,
        _ => return Ok(()),
    };

    // The focuser already carries the offset applied for the PREVIOUS filter.
    // Applying `offset_new` as an absolute shift from the current position
    // would stack offsets and walk focus off across an LRGB/SHO night
    // (e.g. L->R = +30, then R->G would land at reference+40 instead of
    // reference+10, and re-selecting a filter would re-add its offset every
    // time). Move by the DELTA between the new offset and the one currently
    // embodied so the focuser always lands at reference_focus + offset_new.
    let last_applied = match &ctx.run.trigger_state {
        Some(ts) => ts.read().await.latches.last_applied_filter_offset,
        None => 0,
    };
    let delta = offset_new - last_applied;

    if delta == 0 {
        // Already at the correct offset for this filter (re-selecting the same
        // filter, or selecting the reference filter when nothing is applied).
        tracing::debug!(
            "Filter \"{}\": focus offset {} already embodied; no focuser move needed",
            filter_name,
            offset_new
        );
        return Ok(());
    }

    tracing::info!(
        "Applying focus offset for filter \"{}\": embodied {} -> {} ({:+} step delta)",
        filter_name,
        last_applied,
        offset_new,
        delta
    );

    if let Some(cb) = progress_callback {
        cb(60.0, format!("Applying focus offset: {:+} steps", delta));
    }

    let current_pos = match ctx.run.device_ops.focuser_get_position(focuser_id).await {
        Ok(pos) => pos,
        Err(e) => {
            return Err(e.context("failed to read focuser position"));
        }
    };

    let target_pos = current_pos + delta;
    tracing::info!(
        "Focus offset: {} + {} = {} (current + delta = target; filter offset {})",
        current_pos,
        delta,
        target_pos,
        offset_new
    );

    if let Err(e) = ctx
        .run
        .device_ops
        .focuser_move_to(focuser_id, target_pos)
        .await
    {
        return Err(e.context("failed to move focuser"));
    }

    // 60 polls × 500 ms = 30 s — enough for typical filter-offset moves
    // (which are tens of steps), but short enough that a stuck focuser does
    // not block the next exposure. Real verification of `final_pos ==
    // target_pos` happens after the wait so we catch slow-but-completing
    // moves as well as outright failures.
    let mut reached_target = false;
    for _ in 0..60 {
        sleep(Duration::from_millis(500)).await;
        match ctx.run.device_ops.focuser_is_moving(focuser_id).await {
            Ok(false) => {
                reached_target = true;
                break;
            }
            Ok(true) => continue,
            Err(e) => {
                return Err(e.context("failed while checking focuser movement"));
            }
        }
    }

    if !reached_target {
        return Err(DeviceError::Timeout(
            "focuser did not report completion before the timeout window".to_string(),
        ));
    }

    let final_pos = match ctx.run.device_ops.focuser_get_position(focuser_id).await {
        Ok(pos) => pos,
        Err(e) => {
            return Err(e.context("failed to verify final focuser position"));
        }
    };

    if final_pos != target_pos {
        return Err(DeviceError::Failed(format!(
            "target focuser position {} but actual position is {}",
            target_pos, final_pos
        )));
    }

    // Record the offset now embodied in the focuser position so the NEXT
    // filter change moves only by the delta (and re-selecting this filter is a
    // no-op). Without this the offsets accumulate across the night.
    if let Some(ts) = &ctx.run.trigger_state {
        ts.write().await.set_last_applied_filter_offset(offset_new);
    }

    if let Some(cb) = progress_callback {
        cb(
            80.0,
            format!(
                "Focus offset applied: {} -> {} ({:+} steps)",
                current_pos, final_pos, delta
            ),
        );
    }

    tracing::info!(
        "Focus offset for filter \"{}\" applied: {} -> {} (embodied offset now {})",
        filter_name,
        current_pos,
        final_pos,
        offset_new
    );
    Ok(())
}
