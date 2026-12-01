import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:skotiq_core/backend.dart' show HostDataDispatch, HostPlace;
import 'package:skotiq_core/providers.dart'
    show backendProvider, isRemoteClientProvider, isRemoteModeProvider;

/// Whose settings a Settings page edits from this process.
enum SettingsAuthority {
  /// The rig is this machine: its own database.
  thisDevice,

  /// Linked to an imaging host on another machine: the host's settings.
  host,

  /// A client launch that is not linked now (before its first handshake, or
  /// after the link dropped). The host's settings are out of reach, and a row
  /// written here is one the host never reads.
  unreachable,

  /// The phone's demo rig: simulated equipment in this process, which keeps
  /// its own capture paths.
  demo;

  /// Linked to an imaging host now ([isRemoteModeProvider]).
  bool get isLinked => this == host;

  /// The imaging host's data is another machine's ([isRemoteClientProvider]):
  /// linked now, or a client launch.
  bool get isClient => this != thisDevice;
}

/// The one answer every Settings page asks: whose settings it edits.
final settingsAuthorityProvider = Provider<SettingsAuthority>((ref) {
  if (ref.watch(isRemoteModeProvider)) return SettingsAuthority.host;
  if (!ref.watch(isRemoteClientProvider)) return SettingsAuthority.thisDevice;
  final demo = ref.watch(
    backendProvider.select((backend) => backend.hostPlace == HostPlace.demo),
  );
  return demo ? SettingsAuthority.demo : SettingsAuthority.unreachable;
});
