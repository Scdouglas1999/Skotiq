import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import '../../utils/snackbar_helper.dart';
import '../../widgets/troubleshooter/connection_troubleshooter_dialog.dart';

/// A user-started connect: which device is connecting, and a failure that
/// opens the connection troubleshooter with a single retry.
mixin DeviceConnectionMixin<T extends ConsumerStatefulWidget>
    on ConsumerState<T> {
  String? _connectingDeviceId;

  /// The device a connect started here is in flight for; null when none is.
  String? get connectingDeviceId => _connectingDeviceId;

  /// Connects [deviceId] through [connectFn] unless a connect is already in
  /// flight. [confirm] runs first and can cancel (a camera's consent);
  /// [onConnected] runs after a connect that succeeded.
  Future<void> connectDevice({
    required String deviceId,
    required String deviceName,
    required DeviceType deviceType,
    required DriverType driverType,
    required Future<void> Function(String) connectFn,
    Future<bool> Function()? confirm,
    Future<void> Function()? onConnected,
  }) async {
    if (_connectingDeviceId != null) return;

    setState(() => _connectingDeviceId = deviceId);
    try {
      if (confirm != null && !await confirm()) return;
      if (!mounted) return;
      await connectFn(deviceId);

      if (onConnected != null && mounted) {
        await onConnected();
      }
    } catch (e) {
      if (!mounted) return;
      final retry = await showConnectFailureHelp(
        context,
        deviceType: deviceType,
        driverType: driverType,
        failure: e,
        statesReason: true,
      );
      if (retry && mounted) {
        // One retry; a second failure is a snackbar, not the dialog again.
        try {
          await connectFn(deviceId);
          if (onConnected != null && mounted) {
            await onConnected();
          }
        } catch (retryError) {
          if (mounted) {
            context.showErrorSnackBar(
              'Failed to connect $deviceName: $retryError',
            );
          }
        }
      }
    } finally {
      if (mounted) setState(() => _connectingDeviceId = null);
    }
  }
}
