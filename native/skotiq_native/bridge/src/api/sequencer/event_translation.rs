use crate::event::sequencer::{
    InstructionProgressDetail, RecoverySnapshot, RecoveryStage, SequencerEvent,
};

/// The typed event of a step report that is a fact of its own (a frame
/// verdict, a scheduler decision, an integration budget, an adapted exposure,
/// a plugin payload, a photometry result); `None` for a report that is only
/// the step's progress.
#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn typed_sequencer_event_from_progress_detail(
    node_id: &str,
    detail: &skotiq_sequencer::ProgressDetail,
) -> Option<SequencerEvent> {
    use skotiq_sequencer::ProgressDetail as PD;
    // Import the bridge-side `SchedulerScoreEntry` so the FRB-public mapping
    // doesn't reach back into the sequencer crate's internal summary type.
    use crate::event::sequencer::SchedulerScoreEntry;
    match detail {
        PD::FrameAccepted {
            frame,
            total,
            hfr,
            eccentricity,
            star_count,
            accepted_total,
            rejected_total,
            save_path,
            capture,
        } => Some(SequencerEvent::FrameAccepted {
            node_id: node_id.to_string(),
            frame: *frame,
            total: *total,
            hfr: *hfr,
            eccentricity: *eccentricity,
            star_count: *star_count,
            accepted_total: *accepted_total,
            rejected_total: *rejected_total,
            // surface the on-disk save path to Dart so
            // the thumbnail strip can render an inline preview of the
            // accepted frame (mirrors the existing reject_path flow).
            save_path: save_path.clone(),
            // Forwarded verbatim: this is the FITS header's own source, and
            // rewriting or re-deriving any of it here would recreate the
            // second source of truth the payload exists to remove.
            capture: capture.into(),
        }),
        PD::FrameRejected {
            frame,
            total,
            reason,
            hfr,
            eccentricity,
            star_count,
            reject_path,
            consecutive_rejects,
            accepted_total,
            rejected_total,
            // forensics fields — passed through verbatim so the
            // Dart `ForensicsService` can persist them in the
            // `frame_forensics` table.
            likely_cause,
            evidence,
            sky_brightness_at_capture,
            cloud_cover_at_capture,
            wind_at_capture,
            guide_rms_at_capture,
            sensor_temp_at_capture,
            capture,
        } => Some(SequencerEvent::FrameRejected {
            node_id: node_id.to_string(),
            frame: *frame,
            total: *total,
            reason: reason.to_string(),
            hfr: *hfr,
            eccentricity: *eccentricity,
            star_count: *star_count,
            reject_path: reject_path.clone(),
            consecutive_rejects: *consecutive_rejects,
            accepted_total: *accepted_total,
            rejected_total: *rejected_total,
            // forensics — the `LikelyCause` enum's wire-stable
            // `label()` is converted to a String so the FRB schema does
            // not need to mirror the enum on the Dart side. The Dart
            // `ForensicsService` matches against these labels via the
            // `LikelyCauseExt.fromLabel` helper.
            likely_cause_label: likely_cause.map(|c| c.label().to_string()),
            evidence: evidence.clone(),
            sky_brightness_at_capture: *sky_brightness_at_capture,
            cloud_cover_at_capture: *cloud_cover_at_capture,
            wind_at_capture: *wind_at_capture,
            guide_rms_at_capture: *guide_rms_at_capture,
            sensor_temp_at_capture: *sensor_temp_at_capture,
            // Same one-source stamping as the accepted path: a rejected frame
            // is still on disk and still gets a `captured_images` row.
            capture: capture.into(),
        }),
        PD::Scheduler {
            decision_counter,
            picked_target_id,
            picked_target_name,
            picked_score,
            scores,
        } => {
            // Map the internal `SchedulerScoreSummary` to the FRB-facing
            // `SchedulerScoreEntry`. We deliberately collapse to the
            // dashboard-relevant fields (target_id, name, total_score,
            // runnable, skip_reason). Altitude / azimuth / airmass /
            // moon-distance / priority are available via the per-target
            // tooltip elsewhere; surfacing them on every scheduler
            // event would balloon the FRB payload for marginal benefit.
            let entries: Vec<SchedulerScoreEntry> = scores
                .iter()
                .map(|s| SchedulerScoreEntry {
                    target_id: s.target_id.clone(),
                    target_name: s.target_name.clone(),
                    total_score: s.total_score,
                    runnable: s.runnable,
                    reason: s.skip_reason.clone(),
                })
                .collect();
            Some(SequencerEvent::SchedulerDecision {
                node_id: node_id.to_string(),
                decision_counter: *decision_counter,
                picked_target_id: picked_target_id.clone(),
                picked_target_name: picked_target_name.clone(),
                picked_score: *picked_score,
                scores: entries,
            })
        }
        PD::IntegrationBudget {
            target_id,
            filter,
            completed_secs,
            budget_secs,
            fraction,
            budget_met,
        } => Some(SequencerEvent::IntegrationBudget {
            target_id: target_id.clone(),
            filter: filter.clone(),
            completed_secs: *completed_secs,
            budget_secs: *budget_secs,
            fraction: *fraction,
            budget_met: *budget_met,
        }),
        // sky-brightness adaptive exposure.
        PD::ExposureAdjusted {
            adapted_secs,
            nominal_secs,
            sky_brightness_mag,
            filter,
            reason,
            unchanged,
        } => Some(SequencerEvent::ExposureAdjusted {
            node_id: node_id.to_string(),
            adapted_secs: *adapted_secs,
            nominal_secs: *nominal_secs,
            sky_brightness_mag: *sky_brightness_mag,
            filter: filter.clone(),
            reason: reason.as_wire().to_string(),
            unchanged: *unchanged,
        }),
        // plugin-node progress payload. FRB doesn't
        // bridge `serde_json::Value`, so we stringify the detail for
        // the wire. Dart parses with `jsonDecode`.
        PD::PluginNode {
            plugin_id,
            node_type_id,
            detail,
        } => {
            // `to_string` cannot fail for a valid Value; the
            // `unwrap_or` is purely defensive against future
            // serde_json changes.
            let detail_json = serde_json::to_string(detail).unwrap_or_else(|_| "null".to_string());
            Some(SequencerEvent::PluginNodeProgress {
                node_id: node_id.to_string(),
                plugin_id: plugin_id.clone(),
                node_type_id: node_type_id.clone(),
                detail_json,
            })
        }
        // Science / photometry payloads, mirroring the `ProgressDetail` field
        // shapes so the light-curve panel binds to explicit fields.
        PD::PhotometryFrame {
            target_designation,
            reference_stars,
            frame,
            total,
            filter,
            exposure_secs,
            airmass,
            fwhm_arcsec,
            snr,
            mjd_obs,
            frame_start_unix,
            accepted,
            reject_reason,
            reduce_live,
            apply_differential,
        } => Some(SequencerEvent::PhotometryFrame {
            node_id: node_id.to_string(),
            target_designation: target_designation.clone(),
            reference_stars: reference_stars.clone(),
            frame: *frame,
            total: *total,
            filter: filter.clone(),
            exposure_secs: *exposure_secs,
            airmass: *airmass,
            fwhm_arcsec: *fwhm_arcsec,
            snr: *snr,
            mjd_obs: *mjd_obs,
            frame_start_unix: *frame_start_unix,
            accepted: *accepted,
            reject_reason: reject_reason.clone(),
            reduce_live: *reduce_live,
            apply_differential: *apply_differential,
        }),
        PD::PhotometryCadenceBroken {
            frame,
            total,
            gap_secs,
            max_gap_secs,
            cadence_breaks,
        } => Some(SequencerEvent::PhotometryCadenceBroken {
            node_id: node_id.to_string(),
            frame: *frame,
            total: *total,
            gap_secs: *gap_secs,
            max_gap_secs: *max_gap_secs,
            cadence_breaks: *cadence_breaks,
        }),
        PD::PhotometrySummary {
            target_designation,
            filter,
            frames_captured,
            cadence_breaks,
            last_reject_reason,
        } => Some(SequencerEvent::PhotometrySummary {
            node_id: node_id.to_string(),
            target_designation: target_designation.clone(),
            filter: filter.clone(),
            frames_captured: *frames_captured,
            cadence_breaks: *cadence_breaks,
            last_reject_reason: last_reject_reason.clone(),
        }),
        _ => None,
    }
}

impl From<&skotiq_sequencer::ProgressDetail> for InstructionProgressDetail {
    fn from(detail: &skotiq_sequencer::ProgressDetail) -> Self {
        use skotiq_sequencer::ProgressDetail as PD;
        match detail {
            PD::Generic(_) => Self::Generic,
            PD::Exposure {
                frame,
                total,
                duration_secs,
            } => Self::Exposure {
                frame: *frame,
                total: *total,
                duration_secs: *duration_secs,
            },
            PD::Filter { name, position } => Self::Filter {
                name: name.clone(),
                position: *position,
            },
            PD::TargetWaiting {
                target,
                condition,
                altitude_deg,
                floor_deg,
            } => Self::TargetWaiting {
                target: target.clone(),
                condition: condition.clone(),
                altitude_deg: *altitude_deg,
                floor_deg: *floor_deg,
            },
            PD::FlipHold {
                exposure_secs,
                fires_in_secs,
                hour_angle_hours,
                threshold_min,
                ..
            } => Self::FlipHold {
                exposure_secs: *exposure_secs,
                fires_in_secs: *fires_in_secs,
                hour_angle_hours: *hour_angle_hours,
                threshold_min: *threshold_min,
            },
            PD::Center {
                attempt,
                max_attempts,
                last_separation_arcsec,
                solved_ra_hours,
                solved_dec_degrees,
            } => Self::Center {
                attempt: *attempt,
                max_attempts: *max_attempts,
                last_separation_arcsec: *last_separation_arcsec,
                solved_ra_hours: *solved_ra_hours,
                solved_dec_degrees: *solved_dec_degrees,
            },
            PD::Autofocus {
                step,
                total_steps,
                current_hfr,
                star_count,
            } => Self::Autofocus {
                step: *step,
                total_steps: *total_steps,
                current_hfr: *current_hfr,
                star_count: *star_count,
            },
            PD::Thermal {
                current_temp_c,
                target_temp_c,
                cooler_power_percent,
            } => Self::Thermal {
                current_temp_c: *current_temp_c,
                target_temp_c: *target_temp_c,
                cooler_power_percent: *cooler_power_percent,
            },
            PD::MeridianFlipRetry {
                failed_attempt,
                max_attempts,
                retry_in_secs,
            } => Self::MeridianFlipRetry {
                failed_attempt: *failed_attempt,
                max_attempts: *max_attempts,
                retry_in_secs: *retry_in_secs,
            },
            PD::SmartExposure {
                current_filter,
                plan_index,
                total_plans,
                frame_in_plan,
                total_frames,
            } => Self::SmartExposure {
                current_filter: current_filter.clone(),
                plan_index: saturating_u32(*plan_index),
                total_plans: saturating_u32(*total_plans),
                frame_in_plan: *frame_in_plan,
                total_frames: *total_frames,
            },
            PD::ExposureAdjusted {
                adapted_secs,
                nominal_secs,
                sky_brightness_mag,
                filter,
                reason,
                unchanged,
            } => Self::ExposureAdjusted {
                adapted_secs: *adapted_secs,
                nominal_secs: *nominal_secs,
                sky_brightness_mag: *sky_brightness_mag,
                filter: filter.clone(),
                reason: reason.as_wire().to_string(),
                unchanged: *unchanged,
            },
            PD::FrameAccepted { .. } => Self::FrameAccepted,
            PD::FrameRejected { .. } => Self::FrameRejected,
            PD::Scheduler { .. } => Self::Scheduler,
            PD::IntegrationBudget { .. } => Self::IntegrationBudget,
            PD::PluginNode { .. } => Self::PluginNode,
            PD::PhotometryFrame { .. } => Self::PhotometryFrame,
            PD::PhotometryCadenceBroken { .. } => Self::PhotometryCadenceBroken,
            PD::PhotometrySummary { .. } => Self::PhotometrySummary,
            PD::PolarAlignment {
                activity,
                since_unix_ms,
                duration_secs,
                point,
                iteration,
                ..
            } => Self::PolarAlignment {
                activity: *activity,
                since_unix_ms: *since_unix_ms,
                duration_secs: *duration_secs,
                point: *point,
                iteration: *iteration,
            },
        }
    }
}

fn saturating_u32(count: usize) -> u32 {
    u32::try_from(count).unwrap_or(u32::MAX)
}

/// A step's progress as the one event every step report is published as:
/// its words and its report.
#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn instruction_progress_event(
    node_id: &str,
    instruction: &str,
    progress_percent: f64,
    detail: &skotiq_sequencer::ProgressDetail,
) -> SequencerEvent {
    SequencerEvent::InstructionProgress {
        node_id: node_id.to_string(),
        instruction: instruction.to_string(),
        progress_percent,
        detail: detail.detail_text(),
        report: detail.into(),
    }
}

impl From<&skotiq_sequencer::recovery::RecoveryContext> for RecoverySnapshot {
    fn from(ctx: &skotiq_sequencer::recovery::RecoveryContext) -> Self {
        let cause_custom_label = match &ctx.cause {
            skotiq_sequencer::recovery::RecoveryCause::Custom(label) => Some(label.clone()),
            _ => None,
        };
        Self {
            started_at_iso: ctx.started_at.to_rfc3339(),
            cause_kind: ctx.cause.policy().kind.to_string(),
            cause_custom_label,
            last_attempt_at_iso: ctx.last_attempt_at.map(|t| t.to_rfc3339()),
            attempt_count: ctx.attempt_count,
            max_attempts: ctx.max_attempts,
            retry_interval_secs: ctx.retry_interval_secs,
            max_duration_secs: ctx.max_duration_secs,
            phase: ctx.phase.as_wire().to_string(),
            last_error: ctx.last_error.clone(),
        }
    }
}

/// A recovery ladder at `stage`, as the event the app reads.
#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn recovery_event(
    stage: RecoveryStage,
    ctx: &skotiq_sequencer::recovery::RecoveryContext,
) -> SequencerEvent {
    SequencerEvent::Recovery {
        stage,
        snapshot: ctx.into(),
    }
}
