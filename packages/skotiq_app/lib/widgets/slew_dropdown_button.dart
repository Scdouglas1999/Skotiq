import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../services/mount_command_service.dart';
import '../services/slew_and_center.dart';
import '../utils/snackbar_helper.dart';

enum SlewMode {
  slew,

  /// Slew followed by iterative plate-solve centering.
  slewAndCenter,

  slewCenterRotate,
}

/// What one press of a slew menu asks for, and the owner's hooks around it.
class SlewPress {
  const SlewPress({
    required this.ra,
    required this.dec,
    required this.targetName,
    required this.rotation,
    this.beforeDialog,
    this.afterSlew,
  });

  /// Right Ascension in hours.
  final double ra;

  /// Declination in degrees.
  final double dec;

  final String? targetName;

  /// The rotator angle for Slew, Center & Rotate, read once centering
  /// succeeded; null leaves the rotator alone.
  final double? Function() rotation;

  /// Runs between a slew that arrived and the centering dialog.
  final VoidCallback? beforeDialog;

  /// Runs after a plain slew's result was shown.
  final VoidCallback? afterSlew;
}

/// One slew-menu press at a time for the surface that owns it.
///
/// A [SlewDropdownButton] makes its own. A surface whose button can go away
/// while its press still runs (a popup that closes before the centering
/// dialog) owns one and hands it to the button, so the press, its result and
/// the guard against a second press outlive the button.
///
/// A press stops speaking for the owner once the owner is gone, the backend
/// was replaced, or the run was disposed.
class SlewMenuRun extends ChangeNotifier {
  SlewMenuRun(this._owner) {
    _backendSubscription = _owner.ref.listenManual<SkotiqBackend>(
      backendProvider,
      (previous, next) {
        if (previous == null || identical(previous, next)) return;
        _revision++;
        _setInFlight(false);
      },
    );
  }

  final ConsumerState<ConsumerStatefulWidget> _owner;
  late final ProviderSubscription<SkotiqBackend> _backendSubscription;
  bool _inFlight = false;
  int _revision = 0;
  bool _disposed = false;

  bool get inFlight => _inFlight;

  WidgetRef get _ref => _owner.ref;

  void _setInFlight(bool value) {
    if (_disposed || _inFlight == value) return;
    _inFlight = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _backendSubscription.close();
    super.dispose();
  }

  /// Runs [mode] for [press] unless a press is already under way.
  Future<void> start(SlewMode mode, SlewPress press) async {
    if (_inFlight || _disposed || !_owner.mounted) return;
    final revision = ++_revision;
    final backend = _ref.read(backendProvider);
    final context = _owner.context;
    bool isCurrent() =>
        !_disposed &&
        _owner.mounted &&
        revision == _revision &&
        _ref.backendScopeOver(backend).isCurrent;

    _setInFlight(true);
    try {
      switch (mode) {
        case SlewMode.slew:
          await _slew(press, context, isCurrent);
        // The button is busy for the run, not for the dialog: after an abort
        // or a failure it has to offer the slew again, not sit on
        // "Working..." behind a finished result.
        case SlewMode.slewAndCenter:
          await slewAndCenter(
            _ref,
            context,
            ra: press.ra,
            dec: press.dec,
            targetName: press.targetName,
            dialogTitle: press.targetName ?? 'Target',
            isCurrent: isCurrent,
            sameMountAfterSlew: true,
            beforeDialog: press.beforeDialog,
          );
        case SlewMode.slewCenterRotate:
          await slewCenterAndRotate(
            _ref,
            context,
            ra: press.ra,
            dec: press.dec,
            targetName: press.targetName,
            dialogTitle: press.targetName ?? 'Target',
            isCurrent: isCurrent,
            sameMountAfterSlew: true,
            beforeDialog: press.beforeDialog,
            rotation: press.rotation,
            rotationSkipped: (failed) => 'Centering failed: '
                '${failed.errorMessage ?? 'Unknown centering error'} '
                'Rotation was skipped.',
          );
      }
    } finally {
      if (isCurrent()) _setInFlight(false);
    }
  }

  Future<void> _slew(
    SlewPress press,
    BuildContext context,
    bool Function() isCurrent,
  ) async {
    final mountService = _ref.read(mountCommandServiceProvider);
    final result = await mountService.slewTo(
      press.ra,
      press.dec,
      targetName: press.targetName,
    );
    if (!isCurrent() ||
        !context.mounted ||
        !identical(_ref.read(mountCommandServiceProvider), mountService)) {
      return;
    }
    context.showCommandActionResult(result);
    press.afterSlew?.call();
  }
}

/// The slew menu: the filled half runs [defaultMode], the chevron offers
/// Slew, Slew & center and, with a rotator connected and a [targetRotation],
/// Slew, Center & Rotate.
class SlewDropdownButton extends ConsumerStatefulWidget {
  /// Right Ascension in hours.
  final double ra;

  /// Declination in degrees.
  final double dec;

  /// Target name for the centering dialog and the GoTo question.
  final String? targetName;

  /// Target rotation angle in degrees; null hides Slew, Center & Rotate.
  final double? targetRotation;

  final bool isEnabled;

  final ButtonVariant variant;

  final IconData? icon;

  /// Mode executed by the main button.
  final SlewMode defaultMode;

  /// Custom label; defaults to the main mode's label.
  final String? label;

  /// The owner's run when a press must outlive this button; the button makes
  /// its own otherwise.
  final SlewMenuRun? run;

  /// See [SlewPress.beforeDialog].
  final VoidCallback? beforeDialog;

  /// See [SlewPress.afterSlew].
  final VoidCallback? afterSlew;

  const SlewDropdownButton({
    super.key,
    required this.ra,
    required this.dec,
    this.targetName,
    this.targetRotation,
    this.isEnabled = true,
    this.variant = ButtonVariant.primary,
    this.icon,
    this.label,
    this.defaultMode = SlewMode.slew,
    this.run,
    this.beforeDialog,
    this.afterSlew,
  });

  @override
  ConsumerState<SlewDropdownButton> createState() => _SlewDropdownButtonState();
}

class _SlewDropdownButtonState extends ConsumerState<SlewDropdownButton> {
  SlewMenuRun? _ownRun;

  SlewMenuRun get _run => widget.run ?? (_ownRun ??= SlewMenuRun(this));

  @override
  void initState() {
    super.initState();
    _run.addListener(_onRunChanged);
  }

  @override
  void didUpdateWidget(SlewDropdownButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.run ?? _ownRun;
    if (identical(previous, _run)) return;
    previous?.removeListener(_onRunChanged);
    _run.addListener(_onRunChanged);
  }

  @override
  void dispose() {
    _run.removeListener(_onRunChanged);
    _ownRun?.dispose();
    super.dispose();
  }

  void _onRunChanged() {
    if (mounted) setState(() {});
  }

  void _handleSlewMode(SlewMode mode) => _run.start(
        mode,
        SlewPress(
          ra: widget.ra,
          dec: widget.dec,
          targetName: widget.targetName,
          rotation: () => widget.targetRotation,
          beforeDialog: widget.beforeDialog,
          afterSlew: widget.afterSlew,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final rotatorState = ref.watch(rotatorStateProvider);
    final hasRotator =
        rotatorState.connectionState == DeviceConnectionState.connected;
    final mountState = ref.watch(mountStateProvider);
    final isMountConnected =
        mountState.connectionState == DeviceConnectionState.connected;
    final inFlight = _run.inFlight;
    final enabled = widget.isEnabled && isMountConnected && !inFlight;

    final showRotateOption = hasRotator && widget.targetRotation != null;
    // Centering solves frames; without a solver the button offers what it
    // can do (a plain slew) and the centering entries say why they are off.
    final solverMissing = ref.watch(plateSolverReadyProvider) == false;
    final mainMode = solverMissing ? SlewMode.slew : widget.defaultMode;

    final slew = ref.watch(mountSlewProgressProvider);
    final visibleLabel = inFlight
        ? slew == null
            ? 'Working...'
            : 'Slewing · ${formatSlewDistance(slew.remainingDegrees)}'
        : widget.label ??
            switch (mainMode) {
              SlewMode.slew => 'Slew',
              SlewMode.slewAndCenter => 'Slew & center',
              SlewMode.slewCenterRotate => 'Slew, Center & Rotate',
            };

    // The filled half runs the default action; the chevron opens alternatives.
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Expanded(
          // Carries its own name/role/state: SkotiqButton already publishes
          // Semantics(button, enabled, label) and is keyboard-focusable.
          child: SkotiqButton(
            label: visibleLabel,
            icon: widget.icon ?? LucideIcons.move,
            variant: widget.variant,
            onPressed: enabled ? () => _handleSlewMode(mainMode) : null,
          ),
        ),
        const SizedBox(width: 4),
        // PopupMenuButton publishes no name of its own — its child path is
        // Tooltip('Show menu') > InkWell — so the chevron would reach a screen
        // reader as an unnamed control sitting beside "Slew". Name it for what
        // it opens.
        Semantics(
          button: true,
          enabled: enabled,
          label: 'More slew options',
          child: PopupMenuButton<SlewMode>(
            enabled: enabled,
            onSelected: _handleSlewMode,
            offset: const Offset(0, 40),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
            ),
            color: colors.surface,
            tooltip: 'More slew options',
            itemBuilder: (context) => [
              PopupMenuItem<SlewMode>(
                value: SlewMode.slew,
                child: Row(
                  children: [
                    Icon(LucideIcons.move, size: 16, color: colors.textPrimary),
                    const SizedBox(width: 8),
                    Text('Slew', style: TextStyle(color: colors.textPrimary)),
                  ],
                ),
              ),
              _centeringItem(
                colors,
                mode: SlewMode.slewAndCenter,
                icon: LucideIcons.target,
                label: 'Slew & center',
                solverMissing: solverMissing,
              ),
              if (showRotateOption)
                _centeringItem(
                  colors,
                  mode: SlewMode.slewCenterRotate,
                  icon: LucideIcons.rotateCw,
                  label: 'Slew, Center & Rotate',
                  solverMissing: solverMissing,
                ),
            ],
            // Keep the alternatives menu large enough for touch input.
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: SkotiqTokens.minTouchTarget,
                minHeight: SkotiqTokens.minTouchTarget,
              ),
              child: Icon(
                LucideIcons.chevronDown,
                size: 16,
                color: enabled ? colors.textPrimary : colors.textMuted,
              ),
            ),
          ),
        ),
      ],
    );
  }

  PopupMenuItem<SlewMode> _centeringItem(
    SkotiqColors colors, {
    required SlewMode mode,
    required IconData icon,
    required String label,
    required bool solverMissing,
  }) {
    final ink = solverMissing ? colors.textMuted : colors.textPrimary;
    return PopupMenuItem<SlewMode>(
      value: mode,
      enabled: !solverMissing,
      child: Row(
        children: [
          Icon(icon, size: 16, color: ink),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: TextStyle(color: ink)),
                if (solverMissing)
                  Text(
                    'Needs a plate solver',
                    style: SkotiqTypography.caption.copyWith(
                      color: colors.textMuted,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
