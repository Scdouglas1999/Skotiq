/// The session-category events the host publishes when the rig's controlling
/// client changes, so a client can say who took control and why.
enum SessionOwnershipEvent {
  claimed('OwnershipClaimed'),
  takenOver('OwnershipTakenOver'),
  released('OwnershipReleased'),
  autoReleased('OwnershipAutoReleased');

  const SessionOwnershipEvent(this.eventType);

  /// The event type on the wire.
  final String eventType;

  /// The ownership event [eventType] names; null for any other event type.
  static SessionOwnershipEvent? fromWire(String eventType) {
    for (final event in values) {
      if (event.eventType == eventType) return event;
    }
    return null;
  }
}
