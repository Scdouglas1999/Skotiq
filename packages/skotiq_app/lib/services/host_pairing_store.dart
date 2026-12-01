import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_remote_protocol/wire.dart' show HostPairingStore;

/// The pairing store of the server this process runs, or null in an app that
/// runs none: the phone, which never serves clients. The desktop app sets it
/// over the one pairing database its server uses.
final hostPairingStoreProvider = Provider<HostPairingStore?>((ref) => null);
