import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import '../../../widgets/device_lists.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../../utils/snackbar_helper.dart';

/// The focuser's step buttons and its stop, which also cancels a running
/// autofocus.
class FocuserControls extends ConsumerStatefulWidget {
  final bool compact;

  const FocuserControls({super.key, this.compact = false});

  @override
  ConsumerState<FocuserControls> createState() => _FocuserControlsState();
}

class _FocuserControlsState extends ConsumerState<FocuserControls> {
  bool _isMoving = false;
  ProviderSubscription<DeviceService>? _serviceSubscription;

  @override
  void initState() {
    super.initState();
    _serviceSubscription = ref.listenManual<DeviceService>(
      deviceServiceProvider,
      (previous, next) {
        if (previous == null || identical(previous, next)) return;
        if (mounted) {
          setState(() => _isMoving = false);
        }
      },
    );
  }

  @override
  void dispose() {
    _serviceSubscription?.close();
    super.dispose();
  }

  FocuserState? get _focuserState => ref.watch(focuserStateProvider);
  bool get _isConnected =>
      _focuserState?.connectionState == DeviceConnectionState.connected;

  Future<void> _moveRelative(int steps) async {
    final service = ref.read(deviceServiceProvider);
    if (_isMoving || service.isAutofocusRunning) return;
    _isMoving = true;
    setState(() {});
    try {
      await service.moveFocuserRelative(steps);
    } catch (e) {
      if (mounted && _isCurrentService(service)) {
        context
            .showErrorSnackBar('Failed to move focuser: ${userFacingError(e)}');
      }
    } finally {
      if (_isCurrentService(service)) {
        _isMoving = false;
        setState(() {});
      }
    }
  }

  Future<void> _halt() async {
    final service = ref.read(deviceServiceProvider);
    final cancellingAutofocus = service.isAutofocusRunning;
    try {
      if (cancellingAutofocus) {
        await service.cancelAutofocus();
      } else {
        await service.haltFocuser();
      }
    } catch (e) {
      if (mounted && _isCurrentService(service)) {
        context.showErrorSnackBar(
          cancellingAutofocus
              ? 'Failed to cancel autofocus: ${userFacingError(e)}'
              : 'Failed to halt focuser: ${userFacingError(e)}',
        );
      }
    }
  }

  bool _isCurrentService(DeviceService service) =>
      mounted && identical(ref.read(deviceServiceProvider), service);

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final focusSettings = ref.watch(focusSettingsProvider);
    final sessionState = ref.watch(sessionStateProvider);
    final focuserState = ref.watch(focuserStateProvider);
    final stepSize = focusSettings.stepSize;
    final buttonSize = widget.compact ? 32.0 : 40.0;

    final autofocusRunning = sessionState.isAutofocusing;
    final focuserMoving = focuserState.isMoving || _isMoving;
    final runRefusal =
        ref.watch(manualCommandRefusalProvider(RigActivity.focuserMove));
    final canMove = _isConnected &&
        !focuserMoving &&
        !autofocusRunning &&
        runRefusal == null;
    final focuser = ref.watch(connectedFocuserCapabilitiesProvider);
    final maxIncrement = focuser?.maxIncrement;
    // A move the focuser refuses in one go is not offered; a focuser that
    // reports no limit (none, or 0) is offered every move.
    bool fits(int steps) =>
        maxIncrement == null || maxIncrement <= 0 || steps <= maxIncrement;
    String moveLabel(String direction, int steps) {
      if (runRefusal != null) return runRefusal.message;
      final microns = focuserStepsInMicrons(steps, focuser?.stepSize);
      final label = 'Move $direction $steps steps';
      if (!fits(steps)) {
        return '$label (the focuser moves at most $maxIncrement)';
      }
      return microns == null ? label : '$label ($microns)';
    }

    final canHalt = _isConnected && (focuserMoving || autofocusRunning);

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _MoveButton(
          icon: LucideIcons.chevronsLeft,
          label: moveLabel('in', stepSize * 10),
          size: buttonSize,
          onPressed: canMove && fits(stepSize * 10)
              ? () => _moveRelative(-stepSize * 10)
              : null,
        ),
        const SizedBox(width: 4),
        _MoveButton(
          icon: LucideIcons.chevronLeft,
          label: moveLabel('in', stepSize),
          size: buttonSize,
          onPressed:
              canMove && fits(stepSize) ? () => _moveRelative(-stepSize) : null,
        ),
        const SizedBox(width: 4),
        _MoveButton(
          icon: LucideIcons.octagon,
          label: 'Stop the focuser',
          size: buttonSize,
          color: colors.error,
          onPressed: canHalt ? _halt : null,
        ),
        const SizedBox(width: 4),
        _MoveButton(
          icon: LucideIcons.chevronRight,
          label: moveLabel('out', stepSize),
          size: buttonSize,
          onPressed:
              canMove && fits(stepSize) ? () => _moveRelative(stepSize) : null,
        ),
        const SizedBox(width: 4),
        _MoveButton(
          icon: LucideIcons.chevronsRight,
          label: moveLabel('out', stepSize * 10),
          size: buttonSize,
          onPressed: canMove && fits(stepSize * 10)
              ? () => _moveRelative(stepSize * 10)
              : null,
        ),
      ],
    );
  }
}

class _MoveButton extends StatelessWidget {
  final IconData icon;

  /// What the press does, for the tooltip and screen readers: the arrows
  /// alone do not say how far, or that the middle one stops.
  final String label;
  final double size;
  final VoidCallback? onPressed;
  final Color? color;

  const _MoveButton({
    required this.icon,
    required this.label,
    required this.size,
    this.onPressed,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return Material(
      color: colors.surfaceAlt,
      borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
      child: Semantics(
          button: true,
          enabled: onPressed != null,
          label: label,
          child: Tooltip(
              message: label,
              excludeFromSemantics: true,
              child: InkWell(
                onTap: onPressed,
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
                child: SizedBox(
                  width: size,
                  height: size,
                  child: Icon(
                    icon,
                    size: size * 0.5,
                    color: onPressed != null
                        ? (color ?? colors.textPrimary)
                        : colors.textMuted,
                  ),
                ),
              ))),
    );
  }
}
