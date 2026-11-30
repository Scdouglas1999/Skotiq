/// A host this client paired with, as each of its records keeps it: the
/// desktop's linked rig, the phone's saved servers and the pairing a typed
/// address reuses.
abstract interface class PairedHost {
  String get host;
  int get port;

  /// `http` or `https`.
  String get scheme;

  /// The identity the host advertised when this client paired, or null when
  /// it advertised none.
  String? get fingerprint;
}

/// What a host's advertised fingerprint says about whether it is a paired
/// host.
enum HostIdentityMatch {
  /// Both have a fingerprint and they are equal.
  same,

  /// Both have a fingerprint and they differ.
  different,

  /// One side has no fingerprint, so the identity is not proven either way.
  unproven,
}

extension PairedHostIdentity on PairedHost {
  /// Compares [advertised] with the fingerprint this host was paired with,
  /// ignoring case and surrounding space. Each caller decides what an
  /// [HostIdentityMatch.unproven] answer means for it.
  HostIdentityMatch identityOf(String? advertised) {
    final paired = _normalized(fingerprint);
    final live = _normalized(advertised);
    if (paired == null || live == null) return HostIdentityMatch.unproven;
    return paired == live
        ? HostIdentityMatch.same
        : HostIdentityMatch.different;
  }

  /// Whether this host's record is for [host]:[port].
  bool isAt(String host, int port) => this.host == host && this.port == port;
}

String? _normalized(String? fingerprint) {
  final value = fingerprint?.trim().toLowerCase();
  return value == null || value.isEmpty ? null : value;
}
