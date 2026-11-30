//! `IndiEvent` and the broadcast helper.

use super::*;

/// What the connection's reader tells the devices on it as it happens.
#[derive(Debug, Clone)]
pub enum IndiEvent {
    /// A `set*Vector` for the property has been read in full.
    PropertyUpdated(String, String),
    BlobReceived {
        device: String,
        property: String,
        element: String,
        data: Vec<u8>,
        format: String,
        size: usize,
    },
}

pub(super) fn send_indi_event(
    event_tx: &broadcast::Sender<IndiEvent>,
    event: IndiEvent,
    context: &'static str,
) {
    if event_tx.send(event).is_err() {
        tracing::debug!(
            "INDI event dropped in {} because there are no active event subscribers",
            context
        );
    }
}
