use crate::event::bus::{EventPayload, SkotiqEvent};
use crate::event::equipment::{EventCategory, EventSeverity};
use crate::event::system::SystemEvent;
use crate::state::get_state;
use std::sync::atomic::{AtomicU64, Ordering};

/// Events dropped across all event streams, counted when a receiver falls
/// behind and the bus skips events for it.
static TOTAL_DROPPED_EVENTS: AtomicU64 = AtomicU64::new(0);

/// Every event the bus publishes, from the moment of the call. A receiver that
/// falls behind skips the lagged events and gets one `EventsDropped` notice in
/// their place, so it can refresh its state from the source.
pub async fn api_event_stream(
    sink: crate::frb_generated::StreamSink<SkotiqEvent>,
) -> anyhow::Result<()> {
    tracing::info!(
        "[API_EVENT_STREAM] Starting event stream function (buffer size: {})",
        crate::event::bus::DEFAULT_EVENT_BUFFER_SIZE
    );

    let mut rx = get_state().event_bus.subscribe();
    tracing::info!("[API_EVENT_STREAM] Subscribed to event bus");

    loop {
        match rx.recv().await {
            Ok(event) => {
                tracing::debug!(
                    "[API_EVENT_STREAM] Forwarding event to Dart: {:?}",
                    std::mem::discriminant(&event.payload)
                );
                if let Err(err) = sink.add(event) {
                    tracing::warn!("[API_EVENT_STREAM] Failed to send event to Dart: {}", err);
                    break;
                }
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(n)) => {
                let previous_total = TOTAL_DROPPED_EVENTS.fetch_add(n, Ordering::Relaxed);
                let new_total = previous_total + n;

                tracing::warn!(
                    "[API_EVENT_STREAM] Event stream lagged! Skipped {} events (total dropped: {}). \
                    Consider increasing DEFAULT_EVENT_BUFFER_SIZE or optimizing Dart event handling.",
                    n, new_total
                );

                if let Err(err) = sink.add(SkotiqEvent::new(
                    EventSeverity::Warning,
                    EventCategory::System,
                    EventPayload::System(SystemEvent::EventsDropped {
                        dropped_count: n,
                        total_dropped: new_total,
                    }),
                )) {
                    tracing::warn!(
                        "[API_EVENT_STREAM] Failed to send dropped-events notice: {}",
                        err
                    );
                    break;
                }
            }
            Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                tracing::info!("[API_EVENT_STREAM] Event bus closed, stopping stream");
                break;
            }
        }
    }

    Ok(())
}
