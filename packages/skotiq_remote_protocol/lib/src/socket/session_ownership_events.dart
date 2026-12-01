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
}
