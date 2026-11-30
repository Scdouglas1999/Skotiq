/// The ports and probe words of the LAN update push alone, with no package
/// dependencies, for `tools/update_pusher`, which runs outside a package.
/// Installed releases listen on these, so they never change. Everything here
/// is also exported by `wire.dart`.
library;

export 'src/ports.dart';
export 'src/update_push_probe.dart';
