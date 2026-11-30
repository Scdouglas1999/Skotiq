/// The datagram an update pusher (`tools/update_pusher`) broadcasts on
/// `kDiscoveryPort` to find hosts that take LAN update pushes.
const String kUpdatePushProbe = 'SKOTIQ_UPDATE_PUSH';

/// What a host's reply to [kUpdatePushProbe] starts with; JSON follows.
const String kUpdatePushReplyPrefix = 'SKOTIQ_UPDATE_TARGET:';
