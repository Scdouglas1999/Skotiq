import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:skotiq_core/errors.dart' show userFacingError;
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_remote_protocol/client.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:skotiq_app/utils/snackbar_helper.dart';

/// Screen for scanning QR codes to connect to Skotiq servers.
///
/// Pops with one of three results:
///   * [QrConnectionData] — payload was schema-valid, host was local, and the
///     operator confirmed the host+fingerprint sheet.
///   * `null` — operator backed out before a confirmed scan.
///
/// Anything that fails validation surfaces as a snackbar inside the scanner
/// and resumes scanning. Validation is a full schema check, never a
/// `startsWith('{')` sniff, which would admit arbitrary JSON.
class QrScannerScreen extends StatefulWidget {
  final Future<PermissionStatus> Function()? requestCameraPermission;

  const QrScannerScreen({super.key, this.requestCameraPermission});

  @override
  State<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends State<QrScannerScreen> {
  MobileScannerController? _controller;
  // Two flags so we don't fire detect callbacks while a confirmation sheet is
  // open; releasing on cancel lets the operator try a different code without
  // leaving the scanner.
  bool _hasScanned = false;
  bool _confirming = false;
  bool _initializing = false;
  bool _cameraActionPending = false;
  bool _permissionBlocked = false;
  String? _cameraError;

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    if (_initializing) return;
    setState(() {
      _initializing = true;
      _cameraError = null;
      _permissionBlocked = false;
    });
    final oldController = _controller;
    _controller = null;
    try {
      if (oldController != null) {
        await oldController.dispose();
      }
      final status =
          await (widget.requestCameraPermission?.call() ??
              Permission.camera.request());
      if (!status.isGranted) {
        if (mounted) {
          setState(() {
            _permissionBlocked =
                status.isPermanentlyDenied || status.isRestricted;
            _cameraError =
                'Camera permission is required to scan pairing QR codes. '
                'Allow camera access for Skotiq, then retry.';
          });
        }
        return;
      }

      final controller = MobileScannerController(
        detectionSpeed: DetectionSpeed.normal,
        facing: CameraFacing.back,
      );
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _cameraError = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _cameraError =
              'Camera unavailable. Allow camera permission for Skotiq '
              'and try again.\n\n(${userFacingError(e)})';
        });
      }
    } finally {
      if (mounted) setState(() => _initializing = false);
    }
  }

  @override
  void dispose() {
    final controller = _controller;
    _controller = null;
    if (controller != null) unawaited(controller.dispose());
    super.dispose();
  }

  Future<void> _runCameraAction(
    String failurePrefix,
    Future<void> Function(MobileScannerController) action,
  ) async {
    final controller = _controller;
    if (_cameraActionPending || controller == null) return;
    setState(() => _cameraActionPending = true);
    try {
      await action(controller);
    } catch (error) {
      if (mounted) {
        context.showErrorSnackBar('$failurePrefix: ${userFacingError(error)}');
      }
    } finally {
      if (mounted) setState(() => _cameraActionPending = false);
    }
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_hasScanned || _confirming || _controller == null) return;

    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value == null || value.isEmpty) continue;

      // Mark scanned upfront so a stream of identical detections doesn't queue
      // multiple confirmation sheets.
      _hasScanned = true;
      _confirming = true;

      try {
        final data = QrConnectionData.parseStrict(value);
        if (data.host == 'localhost' || data.host == '127.0.0.1') {
          throw const QrValidationException(
            QrRejectionReason.hostNotLocal,
            'QR code points at this computer only (localhost). '
            'Regenerate the code on the desktop after LAN IP is detected.',
          );
        }
        final confirmed = await _confirmConnection(data);
        if (!mounted) return;
        if (confirmed) {
          Navigator.of(context).pop(data);
          return;
        }
        // Operator canceled — let them rescan a different code.
        _confirming = false;
        _hasScanned = false;
        return;
      } on QrValidationException catch (e) {
        if (!mounted) return;
        _confirming = false;
        _hasScanned = false;
        context.showErrorSnackBar(
          'Rejected QR code: ${e.message}',
          duration: const Duration(seconds: 4),
        );
        return;
      } catch (error) {
        if (!mounted) return;
        _confirming = false;
        _hasScanned = false;
        context.showErrorSnackBar(
          'Could not read this QR code: ${userFacingError(error)}',
          duration: const Duration(seconds: 4),
        );
        return;
      }
    }
  }

  Future<bool> _confirmConnection(QrConnectionData data) async {
    final colors = SkotiqColors.of(context);
    final result = await showAdaptiveModal<bool>(
      context: context,
      builder: (modalContext) {
        final maxHeight = MediaQuery.sizeOf(modalContext).height * 0.85;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: 480),
            child: SingleChildScrollView(
              padding: SkotiqTokens.dialogPadding,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Confirm pairing',
                    style: SkotiqTypography.sectionTitle.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: SkotiqTokens.spaceLg),
                  SkotiqCard(
                    padding: SkotiqTokens.cardPadding,
                    variant: CardVariant.elevated,
                    child: Text.rich(
                      TextSpan(
                        style: SkotiqTypography.body.copyWith(
                          color: colors.textPrimary,
                        ),
                        children: [
                          const TextSpan(text: 'Connect to '),
                          TextSpan(
                            text: '${data.host}:${data.webPort}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const TextSpan(text: '?\n\nServer fingerprint: '),
                          TextSpan(
                            text: data.shortFingerprint,
                            style: SkotiqTypography.mono.copyWith(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: SkotiqTokens.spaceMd),
                  Text(
                    'Verify this fingerprint matches the desktop app before continuing.',
                    style: SkotiqTypography.bodySm.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: SkotiqTokens.spaceXl),
                  Row(
                    children: [
                      Expanded(
                        child: SkotiqButton(
                          onPressed: () =>
                              Navigator.of(modalContext).pop(false),
                          label: 'Cancel',
                          variant: ButtonVariant.secondary,
                        ),
                      ),
                      const SizedBox(width: SkotiqTokens.spaceMd),
                      Expanded(
                        child: SkotiqButton(
                          onPressed: () => Navigator.of(modalContext).pop(true),
                          label: 'Connect',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    return result == true;
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);

    return Scaffold(
      backgroundColor: colors.background,
      body: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Container(
              constraints: const BoxConstraints(
                minHeight: ShellChromeMetrics.pageHeaderHeightNarrow,
              ),
              padding: const EdgeInsets.symmetric(
                horizontal: SkotiqTokens.spaceMd,
              ),
              decoration: BoxDecoration(
                color: colors.surface,
                border: Border(bottom: BorderSide(color: colors.border)),
              ),
              child: Row(
                children: [
                  SkotiqIconButton(
                    icon: LucideIcons.x,
                    tooltip: 'Close scanner',
                    size: IconButtonSize.sm,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: SkotiqTokens.spaceSm),
                  Expanded(
                    child: Text(
                      'Scan QR Code',
                      style: SkotiqTypography.pageTitle.copyWith(
                        color: colors.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_controller case final controller?)
                    ValueListenableBuilder<MobileScannerState>(
                      valueListenable: controller,
                      builder: (context, camera, _) {
                        final ready = camera.isInitialized && camera.isRunning;
                        final torchAvailable =
                            camera.torchState != TorchState.unavailable;
                        final canSwitch =
                            camera.availableCameras == null ||
                            camera.availableCameras! > 1;
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SkotiqIconButton(
                              icon: camera.torchState == TorchState.on
                                  ? LucideIcons.zap
                                  : LucideIcons.zapOff,
                              size: IconButtonSize.sm,
                              tooltip: torchAvailable
                                  ? 'Toggle torch'
                                  : 'Torch unavailable',
                              onPressed:
                                  ready &&
                                      torchAvailable &&
                                      !_cameraActionPending
                                  ? () => _runCameraAction(
                                      'Could not toggle the torch',
                                      (value) => value.toggleTorch(),
                                    )
                                  : null,
                            ),
                            const SizedBox(width: SkotiqTokens.spaceXs),
                            SkotiqIconButton(
                              icon: LucideIcons.switchCamera,
                              size: IconButtonSize.sm,
                              tooltip: canSwitch
                                  ? 'Switch camera'
                                  : 'No second camera available',
                              onPressed:
                                  ready && canSwitch && !_cameraActionPending
                                  ? () => _runCameraAction(
                                      'Could not switch cameras',
                                      (value) => value.switchCamera(),
                                    )
                                  : null,
                            ),
                          ],
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Stack(
              children: [
                if (_initializing)
                  const Center(
                    child: SkotiqMark(
                      motion: SkotiqMarkMotion.loading,
                      size: 36,
                    ),
                  )
                else if (_cameraError != null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(SkotiqTokens.space2xl),
                      child: _CameraRecovery(
                        message: _cameraError!,
                        showSettings: _permissionBlocked,
                        onRetry: _initCamera,
                      ),
                    ),
                  )
                else if (_controller != null)
                  MobileScanner(
                    controller: _controller,
                    onDetect: _onDetect,
                    overlayBuilder: (context, constraints) {
                      final maxFit =
                          (constraints.biggest.shortestSide -
                                  SkotiqTokens.space2xl)
                              .clamp(80.0, 280.0);
                      final overlaySize =
                          (constraints.biggest.shortestSide * 0.65).clamp(
                            80.0,
                            maxFit,
                          );
                      return Center(
                        child: Container(
                          width: overlaySize,
                          height: overlaySize,
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: colors.primary,
                              width: 2.5,
                            ),
                            borderRadius: SkotiqTokens.borderRadiusLg,
                          ),
                        ),
                      );
                    },
                    errorBuilder: (context, error, _) => _CameraRecovery(
                      message: 'The camera stopped: ${userFacingError(error)}',
                      showSettings:
                          error.errorCode ==
                          MobileScannerErrorCode.permissionDenied,
                      onRetry: _initCamera,
                    ),
                  ),
              ],
            ),
          ),
          // Instructions, kept clear of the system navigation bar and cutouts.
          Container(
            width: double.infinity,
            color: colors.surface,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SkotiqTokens.spaceXl,
                  vertical: SkotiqTokens.spaceLg,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Scan the QR code on your imaging computer',
                          textAlign: TextAlign.center,
                          style: SkotiqTypography.sectionTitle.copyWith(
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: SkotiqTokens.spaceXs),
                        Text(
                          'Open Settings → Remote access and press Start pairing '
                          'to show it.',
                          textAlign: TextAlign.center,
                          style: SkotiqTypography.bodySm.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CameraRecovery extends StatelessWidget {
  final String message;
  final bool showSettings;
  final Future<void> Function() onRetry;

  const _CameraRecovery({
    required this.message,
    required this.showSettings,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(SkotiqTokens.space2xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                LucideIcons.cameraOff,
                color: colors.warning,
                size: SkotiqTokens.iconXl,
              ),
              const SizedBox(height: SkotiqTokens.spaceMd),
              Text(
                message,
                textAlign: TextAlign.center,
                style: SkotiqTypography.body.copyWith(
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: SkotiqTokens.spaceLg),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: SkotiqTokens.spaceSm,
                runSpacing: SkotiqTokens.spaceSm,
                children: [
                  SkotiqButton(
                    label: 'Retry camera',
                    onPressed: () => unawaited(onRetry()),
                  ),
                  if (showSettings)
                    SkotiqButton(
                      label: 'Open settings',
                      variant: ButtonVariant.secondary,
                      onPressed: () => unawaited(openAppSettings()),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
