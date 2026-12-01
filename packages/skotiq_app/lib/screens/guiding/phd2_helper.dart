import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import '../../utils/snackbar_helper.dart';

/// Connects to the PHD2 the saved settings name, showing a failure on
/// [context].
Future<void> connectPhd2(WidgetRef ref, {BuildContext? context}) async {
  try {
    await ref.read(phd2ControllerProvider).connectFromSettings();
  } catch (e) {
    if (context != null && context.mounted) {
      context
          .showErrorSnackBar('PHD2 connection failed: ${userFacingError(e)}');
    }
  }
}

/// Disconnects from PHD2.
///
/// Awaited with error handling so a failing teardown surfaces to the user
/// instead of escaping as an unhandled Future. The controller's `disconnect()`
/// runs its authoritative steps (latch the user-disconnect intent, cancel the
/// relaunch backoff, mark the disconnect user-initiated) SYNCHRONOUSLY before
/// its first await, so the auto-relaunch path is already suppressed regardless
/// of how this Future settles.
Future<void> disconnectPhd2(WidgetRef ref, {BuildContext? context}) async {
  try {
    await ref.read(phd2ControllerProvider).disconnect();
  } catch (e) {
    if (context != null && context.mounted) {
      context.showErrorSnackBar(
        'PHD2 disconnect failed: ${userFacingError(e)}',
      );
    }
  }
}
