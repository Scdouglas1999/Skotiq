/// What only a client of an imaging host runs: finding hosts, probing them
/// and pairing with one. Import `wire.dart` beside it for the shared
/// definitions, including the LAN alert datagram.
library;

export 'src/discovery.dart';
export 'src/enhanced_discovery.dart';
export 'src/host_info.dart';
export 'src/remote_pairing_client.dart';
export 'src/rig_discovery.dart';
export 'src/local_addresses.dart';
export 'src/tailnet_detector.dart';
