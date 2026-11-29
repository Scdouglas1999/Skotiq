use crate::event::depthlock_events::DepthLockEvent;
use crate::event::equipment::{EquipmentEvent, EventCategory, EventSeverity};
use crate::event::guiding::GuidingEvent;
use crate::event::imaging::{
    ImagingEvent, PolarAlignmentEvent, PolarAlignmentImageEvent, PolarAlignmentStatus,
};
use crate::event::sequencer::SequencerEvent;
use crate::event::system::{SafetyEvent, SystemEvent};
use flutter_rust_bridge::frb;
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicU64, Ordering};
use tokio::sync::broadcast;

/// Default event buffer size: 4096 broadcast slots, enough for the burstiest
/// producers (autofocus loops, 10 Hz guiding corrections). A receiver that falls
/// further behind than this gets `Lagged` and skips to the latest events.
pub const DEFAULT_EVENT_BUFFER_SIZE: usize = 4096;

/// A unified event that can be any category
#[frb]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SkotiqEvent {
    /// Unique within the process, increasing in publish-call order.
    pub event_id: u64,
    /// Timestamp when the event was created (milliseconds since Unix epoch)
    pub timestamp: i64,
    /// Severity level of the event
    pub severity: EventSeverity,
    /// Category of the event
    pub category: EventCategory,
    /// The actual event data
    pub payload: EventPayload,
    /// Event ID that caused this event (for causality tracking)
    /// None if this is a root event (no causal parent)
    #[serde(skip_serializing_if = "Option::is_none")]
    pub caused_by: Option<u64>,
    /// Correlation ID for grouping related events (e.g., all events from one exposure)
    #[serde(skip_serializing_if = "Option::is_none")]
    pub correlation_id: Option<String>,
    /// Device ID if this event is device-related
    #[serde(skip_serializing_if = "Option::is_none")]
    pub device_id: Option<String>,
}

/// Event payload - one of the specific event types
#[frb]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum EventPayload {
    Equipment(EquipmentEvent),
    Imaging(ImagingEvent),
    Guiding(GuidingEvent),
    Sequencer(SequencerEvent),
    Safety(SafetyEvent),
    System(SystemEvent),
    PolarAlignment(PolarAlignmentEvent),
    PolarAlignmentStatus(PolarAlignmentStatus),
    PolarAlignmentImage(PolarAlignmentImageEvent),
    DepthLock(DepthLockEvent),
}

static NEXT_EVENT_ID: AtomicU64 = AtomicU64::new(1);

impl SkotiqEvent {
    /// A new event, stamped now, with the next event id.
    pub(crate) fn new(
        severity: EventSeverity,
        category: EventCategory,
        payload: EventPayload,
    ) -> Self {
        Self {
            event_id: NEXT_EVENT_ID.fetch_add(1, Ordering::Relaxed),
            timestamp: chrono::Utc::now().timestamp_millis(),
            severity,
            category,
            payload,
            caused_by: None,
            correlation_id: None,
            device_id: None,
        }
    }

    pub(crate) fn for_device(mut self, device_id: &str) -> Self {
        self.device_id = Some(device_id.to_string());
        self
    }
}

pub type SharedEventBus = std::sync::Arc<EventBus>;

pub struct EventBus {
    sender: broadcast::Sender<SkotiqEvent>,
}

impl EventBus {
    pub fn new(capacity: usize) -> Self {
        let (sender, _) = broadcast::channel(capacity);
        Self { sender }
    }

    /// Publish an event to all subscribers and return its id.
    pub fn publish(&self, event: SkotiqEvent) -> u64 {
        let event_id = event.event_id;
        // An error only means nobody is subscribed yet.
        let _ = self.sender.send(event);
        event_id
    }

    pub fn subscribe(&self) -> broadcast::Receiver<SkotiqEvent> {
        self.sender.subscribe()
    }

    pub fn subscriber_count(&self) -> usize {
        self.sender.receiver_count()
    }
}

impl Default for EventBus {
    fn default() -> Self {
        Self::new(DEFAULT_EVENT_BUFFER_SIZE)
    }
}
