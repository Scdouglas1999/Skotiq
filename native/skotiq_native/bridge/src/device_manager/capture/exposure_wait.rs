use crate::adaptive_polling::AdaptivePoller;
use crate::event::equipment::EventSeverity;
use crate::event::imaging::ImagingEvent;
use crate::state::SharedAppState;
use skotiq_sequencer::{DeviceError, DeviceResult};
use std::collections::HashMap;
use std::sync::{Arc, OnceLock};
use tokio::sync::Mutex;

pub(crate) const EXPOSURE_COMPLETION_MARGIN: std::time::Duration =
    std::time::Duration::from_secs(60);

pub(crate) static EXPOSURE_ABORT_GENERATIONS: OnceLock<Mutex<HashMap<String, u64>>> =
    OnceLock::new();

pub(crate) fn exposure_abort_generations() -> &'static Mutex<HashMap<String, u64>> {
    EXPOSURE_ABORT_GENERATIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

pub(crate) async fn exposure_abort_generation(camera_id: &str) -> u64 {
    *exposure_abort_generations()
        .lock()
        .await
        .get(camera_id)
        .unwrap_or(&0)
}

/// Invalidate the in-flight acquisition before issuing a hardware abort.
///
/// Some camera SDKs report a terminal Success immediately after StopExposure.
/// Without a generation check the original task then downloads and publishes
/// that aborted buffer as a valid image.
pub(crate) async fn mark_camera_exposure_aborted(camera_id: &str) {
    let mut generations = exposure_abort_generations().lock().await;
    let entry = generations.entry(camera_id.to_string()).or_default();
    *entry = entry.wrapping_add(1);
}

pub(crate) fn exposure_completion_timeout(duration_secs: f64) -> std::time::Duration {
    std::time::Duration::from_secs_f64(duration_secs.max(0.0)) + EXPOSURE_COMPLETION_MARGIN
}

/// How [`watch_exposure`] follows an exposure.
pub(crate) enum Watch<'a> {
    /// A frame for the run, a preview, autofocus or a solve. Polls back off
    /// to the end of the exposure and progress is published. Once the abort
    /// generation moves away from `acquisition_generation` (read when the
    /// acquisition started) the operator has aborted and the watch ends at
    /// once: a driver that answers "not complete" for an exposure it was
    /// told to stop would otherwise keep the preview counting down a frame
    /// that never arrives.
    Imaging {
        app_state: &'a SharedAppState,
        acquisition_generation: u64,
    },
    /// A built-in guider frame: polled every 100 ms, nothing published.
    Guiding,
}

const GUIDE_POLL_INTERVAL: std::time::Duration = std::time::Duration::from_millis(100);

/// Why [`watch_exposure`] ended without the exposure completing.
#[derive(Debug)]
pub(crate) enum WatchEnd<E> {
    /// `timeout_after` passed.
    Deadline,
    /// A status poll did not return before `timeout_after`.
    PollStalled,
    /// A status poll failed.
    Poll(E),
}

/// Poll `is_complete` until the exposure of `duration_secs` on `camera_id`
/// is done, it was aborted (imaging), or `timeout_after` passes.
pub(crate) async fn watch_exposure<F, Fut, E>(
    camera_id: &str,
    duration_secs: f64,
    timeout_after: std::time::Duration,
    watch: Watch<'_>,
    mut is_complete: F,
) -> Result<(), WatchEnd<E>>
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = Result<bool, E>>,
{
    let start_time = std::time::Instant::now();
    let exposure = std::time::Duration::from_secs_f64(duration_secs.max(0.0));
    let mut reading_out = false;
    let mut poller: AdaptivePoller<bool> = AdaptivePoller::exposure();

    loop {
        if let Watch::Imaging {
            acquisition_generation,
            ..
        } = watch
        {
            if exposure_abort_generation(camera_id).await != acquisition_generation {
                return Ok(());
            }
        }
        let elapsed_now = start_time.elapsed();
        if elapsed_now >= timeout_after {
            return Err(WatchEnd::Deadline);
        }
        let remaining = timeout_after - elapsed_now;

        // Each poll is bounded by the remaining deadline: a status call that
        // stalls (a USB hiccup, a shared vendor SDK mutex held by a wedged
        // download) would otherwise never return to the check.
        let polled = tokio::time::timeout(remaining, is_complete())
            .await
            .map_err(|_| WatchEnd::PollStalled)?;
        match polled {
            Ok(true) => return Ok(()),
            Ok(false) => {}
            Err(error) => return Err(WatchEnd::Poll(error)),
        }

        let Watch::Imaging { app_state, .. } = watch else {
            tokio::time::sleep(GUIDE_POLL_INTERVAL).await;
            continue;
        };
        let elapsed = start_time.elapsed();
        let progress = if duration_secs > 0.0 {
            (elapsed.as_secs_f64() / duration_secs).min(1.0)
        } else {
            1.0
        };
        let remaining_secs = (duration_secs - elapsed.as_secs_f64()).max(0.0);

        app_state.publish_imaging_event(
            ImagingEvent::ExposureProgress {
                progress,
                remaining_secs,
            },
            EventSeverity::Info,
        );

        // The backoff never sleeps past the end of the exposure: the poll
        // lands when the shutter closes, and from there the readout is polled
        // from the base interval again, so a frame is fetched when it is
        // ready rather than up to a whole backed-off interval later.
        let until_exposure_end = exposure.saturating_sub(start_time.elapsed());
        let wait = if until_exposure_end.is_zero() {
            if !reading_out {
                reading_out = true;
                poller.reset();
            }
            poller.tick(&false)
        } else {
            poller.tick(&false).min(until_exposure_end)
        };
        let remaining_timeout = timeout_after.saturating_sub(start_time.elapsed());
        tokio::time::sleep(wait.min(remaining_timeout)).await;
    }
}

/// [`watch_exposure`] of an imaging frame, its ends in the sequencer's words.
pub(crate) async fn wait_for_camera_exposure_complete<F, Fut>(
    camera_id: &str,
    duration_secs: f64,
    timeout_after: std::time::Duration,
    acquisition_generation: u64,
    app_state: &SharedAppState,
    is_complete: F,
) -> DeviceResult<()>
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = DeviceResult<bool>>,
{
    let watch = Watch::Imaging {
        app_state,
        acquisition_generation,
    };
    watch_exposure(camera_id, duration_secs, timeout_after, watch, is_complete)
        .await
        .map_err(|end| match end {
            WatchEnd::Deadline => DeviceError::Timeout(format!(
                "Exposure on {} did not complete within {:.1}s timeout ({:.1}s requested exposure plus safety margin)",
                camera_id,
                timeout_after.as_secs_f64(),
                duration_secs
            )),
            WatchEnd::PollStalled => DeviceError::Timeout(format!(
                "Exposure status poll on {} did not return within the {:.1}s deadline ({:.1}s requested exposure plus safety margin)",
                camera_id,
                timeout_after.as_secs_f64(),
                duration_secs
            )),
            WatchEnd::Poll(error @ (DeviceError::Failed(_) | DeviceError::SessionLost(_))) => {
                error.context("Failed to check exposure status")
            }
            WatchEnd::Poll(other) => other,
        })
}

/// Own the sensor from configuration through download. A second consumer must
/// never replace an exposure or read its buffer, even if its UI state is stale.
static CAMERA_ACQUISITIONS: OnceLock<Mutex<HashMap<String, Arc<Mutex<()>>>>> = OnceLock::new();

pub(crate) async fn camera_acquisition_in_progress(camera_id: &str) -> bool {
    let owners = CAMERA_ACQUISITIONS
        .get_or_init(|| Mutex::new(HashMap::new()))
        .lock()
        .await;
    owners
        .get(camera_id)
        .is_some_and(|owner| owner.try_lock().is_err())
}

pub(crate) async fn claim_camera_acquisition(
    camera_id: &str,
) -> DeviceResult<tokio::sync::OwnedMutexGuard<()>> {
    let owner = CAMERA_ACQUISITIONS
        .get_or_init(|| Mutex::new(HashMap::new()))
        .lock()
        .await
        .entry(camera_id.to_owned())
        .or_insert_with(|| Arc::new(Mutex::new(())))
        .clone();
    owner.try_lock_owned().map_err(|_| {
        format!(
            "Camera {} is busy acquiring or downloading another frame; wait for it to finish",
            camera_id
        )
        .into()
    })
}

#[cfg(test)]
mod wait_tests {
    use super::*;

    /// The poll backs off to 2 s during a long exposure; without the cap the
    /// completion of a 2 s exposure was seen at 2.64 s.
    #[tokio::test]
    async fn an_exposure_is_collected_when_it_ends_not_a_backoff_later() {
        let started = std::time::Instant::now();
        let duration = 2.0;
        wait_for_camera_exposure_complete(
            "wait-test-camera",
            duration,
            exposure_completion_timeout(duration),
            exposure_abort_generation("wait-test-camera").await,
            crate::state::get_state(),
            || async move { Ok(started.elapsed().as_secs_f64() >= duration) },
        )
        .await
        .expect("exposure completes");
        let seen = started.elapsed().as_secs_f64();
        assert!(
            seen < duration + 0.25,
            "a {duration} s exposure was collected after {seen:.2} s"
        );
    }
}

#[cfg(test)]
mod guide_watch_tests {
    use super::*;

    /// A guide camera whose status read never returns (a USB stall, a wedged
    /// SDK) ends the watch at its deadline, so stopping the guider, which
    /// joins the loop, does not hang with it.
    #[tokio::test]
    async fn a_guide_frame_whose_status_poll_hangs_ends_at_its_deadline() {
        let watched = tokio::time::timeout(
            std::time::Duration::from_secs(5),
            watch_exposure(
                "hung-guide-camera",
                0.0,
                std::time::Duration::from_millis(300),
                Watch::Guiding,
                || std::future::pending::<Result<bool, ()>>(),
            ),
        )
        .await
        .expect("the watch ends at its deadline");
        assert!(matches!(watched, Err(WatchEnd::PollStalled)), "{watched:?}");
    }
}

#[cfg(test)]
mod readout_tests {
    use super::*;

    /// A camera that reports its frame 0.3 s after the shutter closes: the
    /// first poll at the end of the exposure sees "not ready", and the next
    /// one must come from the base interval, not the 2 s backoff.
    #[tokio::test]
    async fn a_frame_ready_shortly_after_the_exposure_is_collected_within_the_base_polls() {
        let started = std::time::Instant::now();
        let (duration, readout) = (3.0, 0.3);
        wait_for_camera_exposure_complete(
            "readout-test-camera",
            duration,
            exposure_completion_timeout(duration),
            exposure_abort_generation("readout-test-camera").await,
            crate::state::get_state(),
            || async move { Ok(started.elapsed().as_secs_f64() >= duration + readout) },
        )
        .await
        .expect("exposure completes");
        let seen = started.elapsed().as_secs_f64();
        assert!(
            seen < duration + readout + 0.5,
            "a frame ready at {:.1} s was collected after {seen:.2} s",
            duration + readout
        );
    }
}

#[cfg(test)]
mod ownership_tests {
    use super::*;
    use crate::unified_device_ops::create_unified_device_ops;

    #[tokio::test]
    async fn competing_consumer_cannot_claim_sensor_until_download_finishes() {
        let sequence = claim_camera_acquisition("ownership-camera").await.unwrap();
        assert!(claim_camera_acquisition("ownership-camera").await.is_err());
        let ops = create_unified_device_ops();
        let competing_capture = ops
            .camera_start_exposure(skotiq_sequencer::ExposureRequest::new(
                "ownership-camera",
                5.0,
            ))
            .await;
        assert!(competing_capture
            .unwrap_err()
            .to_string()
            .contains("busy acquiring or downloading"));
        let other_camera = claim_camera_acquisition("other-camera").await.unwrap();
        assert!(camera_acquisition_in_progress("ownership-camera").await);
        drop(sequence);
        assert!(!camera_acquisition_in_progress("ownership-camera").await);
        assert!(claim_camera_acquisition("ownership-camera").await.is_ok());
        drop(other_camera);
    }
}
