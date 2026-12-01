/// Per-device notification preferences — one row of `device_push_prefs`,
/// flattened. A delivery consults [allows] for each token before sending.
class DevicePushPreferences {
  /// Master per-device gate. When false the device receives no cellular push.
  final bool enabled;
  final bool muteSequenceFailed;
  final bool muteWeatherUnsafe;
  final bool muteGuidingLost;
  final bool muteAutofocusFailed;
  final bool muteEquipmentDisconnected;

  const DevicePushPreferences({
    this.enabled = true,
    this.muteSequenceFailed = false,
    this.muteWeatherUnsafe = false,
    this.muteGuidingLost = false,
    this.muteAutofocusFailed = false,
    this.muteEquipmentDisconnected = false,
  });

  /// The default applied when a device has never written a prefs row: every
  /// category enabled. A freshly paired phone receives every critical until
  /// the operator mutes something.
  static const DevicePushPreferences allEnabled = DevicePushPreferences();

  /// Whether a frame for [eventType] (a `NotificationCategory.storageKey` ==
  /// the enum name, read from `frame.data['eventType']`) should be delivered
  /// to this device. NOTE: this is the per-event key (`weatherUnsafe`,
  /// `guidingLost`, …), NOT the coarse `EventCategory` carried in
  /// `frame.data['category']` (`safety`, `guiding`, …) — the mute flags are
  /// per-event, so the gate must match the per-event key. The master [enabled]
  /// gate wins; an unknown event type is never muted (fail-open so a new
  /// critical event still reaches the operator before prefs catch up).
  bool allows(String? eventType) {
    if (!enabled) return false;
    final muted = _mutedBy[eventType];
    return muted == null || !muted(this);
  }

  /// The event types a device can mute, each with the switch that mutes it.
  /// The words are the host's notification category names; a core test
  /// checks each one still names a category.
  static final Map<String, bool Function(DevicePushPreferences)> _mutedBy = {
    'sequenceFailed': (p) => p.muteSequenceFailed,
    'exposureFailed': (p) => p.muteSequenceFailed,
    'weatherUnsafe': (p) => p.muteWeatherUnsafe,
    'guidingLost': (p) => p.muteGuidingLost,
    'autofocusFailed': (p) => p.muteAutofocusFailed,
    'equipmentDisconnected': (p) => p.muteEquipmentDisconnected,
  };

  /// The event types [allows] can mute.
  static Iterable<String> get mutableEventTypes => _mutedBy.keys;
}
