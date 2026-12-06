/// How this app opens its way of linking to a rig, phone or desktop. Every
/// control that offers a link or a relink asks here.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart' show ConnectPairingFailed;
import 'package:skotiq_remote_protocol/client.dart';

import '../../utils/snackbar_helper.dart';
import 'link_rig_dialog.dart';

/// Opens this app's one way of linking to a rig. On the desktop that is the
/// link dialog (find a rig or type its address, pair, restart linked); the
/// phone's shell replaces it with its connection screen, which runs the
/// phone's connect flow.
final openRigConnectProvider = StateProvider<void Function(BuildContext)>(
  (ref) => (context) => unawaited(showLinkRigDialog(context)),
);

/// Opens the link flow [openRigConnectProvider] names for this app.
void openRigConnect(BuildContext context, WidgetRef ref) =>
    ref.read(openRigConnectProvider)(context);

/// Looks for imaging computers on the local network, the full list each time
/// it changes; the stream ends when the look ends. A provider so widget tests
/// answer offline.
final rigBrowserProvider = Provider<Stream<List<DiscoveredServer>> Function()>(
  (_) => () => RigDiscovery.browse(),
);

/// Links to [server], a computer found on the network, through this app's
/// own link flow: the desktop's link dialog pairing with it, or the phone's
/// connection screen linking to it.
final linkFoundRigProvider =
    StateProvider<void Function(BuildContext, DiscoveredServer)>(
  (ref) => (context, server) => unawaited(
        showLinkRigDialog(context, request: LinkRigRequest.pair(server)),
      ),
);

/// Opens the code pairing that grants admin access, where this app linked to
/// the host itself: a desktop repairs its remembered link, a phone pairs the
/// rig it is linked to again. A launch linked by flags has nothing to repair
/// here.
VoidCallback? relinkWithAdminAccess(BuildContext context, WidgetRef ref) {
  final rig = ref.watch(launchLinkedRigProvider);
  if (rig != null) {
    return () => unawaited(
          showLinkRigDialog(
            context,
            request:
                LinkRigRequest.repair(rig, preferCode: true, fullAccess: true),
          ),
        );
  }
  final phoneLinked = ref.watch(launchRoleProvider) == LaunchRole.mobile &&
      ref.watch(linkedHostLinkProvider) != null;
  if (!phoneLinked) return null;
  return () => unawaited(_pairPhoneAgain(context, ref));
}

Future<void> _pairPhoneAgain(BuildContext context, WidgetRef ref) async {
  final connection = ref.read(rigConnectionProvider);
  if (await connection.pairAgain() || !context.mounted) return;
  if (connection.state.problem case ConnectPairingFailed(:final failure)) {
    context.showErrorSnackBar('Pairing did not finish: ${failure.message}');
  }
}
