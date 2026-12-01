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

  final ButtonSize size;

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

  /// The chevron segment's tooltip and accessible label.
  static const String menuTooltip = 'More slew options';

  /// The same split button, disabled, for a place that has no target yet,
  /// so the control keeps its shape when one arrives.
  static Widget disabled({
    Key? key,
    ButtonSize size = ButtonSize.medium,
    ButtonVariant variant = ButtonVariant.primary,
  }) =>
      SkotiqSplitButton<SlewMode>(
        key: key,
        label: 'Slew',
        icon: LucideIcons.move,
        variant: variant,
        size: size,
        menuTooltip: menuTooltip,
        entries: const <SkotiqMenuEntry<SlewMode>>[],
        onSelected: null,
      );

  const SlewDropdownButton({
    super.key,
    required this.ra,
    required this.dec,
    this.targetName,
    this.targetRotation,
    this.isEnabled = true,
    this.variant = ButtonVariant.primary,
    this.size = ButtonSize.medium,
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

    SkotiqMenuChoice<SlewMode> centering(
      SlewMode mode,
      IconData icon,
      String label,
    ) =>
        SkotiqMenuChoice<SlewMode>(
          mode,
          label,
          icon: icon,
          enabled: !solverMissing,
          subtitle: solverMissing ? 'Needs a plate solver' : null,
        );

    // The face runs the default action; the chevron opens the alternatives.
    return SkotiqSplitButton<SlewMode>(
      label: visibleLabel,
      icon: widget.icon ?? LucideIcons.move,
      variant: widget.variant,
      size: widget.size,
      onPressed: enabled ? () => _handleSlewMode(mainMode) : null,
      menuTooltip: SlewDropdownButton.menuTooltip,
      onSelected: enabled ? _handleSlewMode : null,
      entries: <SkotiqMenuEntry<SlewMode>>[
        const SkotiqMenuChoice<SlewMode>(
          SlewMode.slew,
          'Slew',
          icon: LucideIcons.move,
        ),
        centering(SlewMode.slewAndCenter, LucideIcons.target, 'Slew & center'),
        if (showRotateOption)
          centering(
            SlewMode.slewCenterRotate,
            LucideIcons.rotateCw,
            'Slew, Center & Rotate',
          ),
      ],
    );
  }
}
