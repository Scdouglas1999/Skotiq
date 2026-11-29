part of '../mobile_widgets.dart';

class MobileSlewControls extends ConsumerWidget {
  final SkotiqColors colors;
  final bool slewMode;
  final VoidCallback onToggleSlewMode;
  final VoidCallback onStopSlew;

  const MobileSlewControls({
    super.key,
    required this.colors,
    required this.slewMode,
    required this.onToggleSlewMode,
    required this.onStopSlew,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mountState = ref.watch(mountStateProvider);
    final isConnected =
        mountState.connectionState == DeviceConnectionState.connected;
    final isSlewing = mountState.isSlewing;

    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: ImageOverlayColors.shadow.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusInline8),
        border: slewMode ? Border.all(color: colors.warning, width: 2) : null,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MobileControlButton(
            key: TourTarget.planetariumSlewButton.key,
            icon: SkotiqIcons.move,
            isActive: slewMode,
            isEnabled: isConnected,
            onTap: isConnected ? onToggleSlewMode : null,
            activeColor: colors.warning,
          ),
          const SizedBox(height: 4),
          MobileControlButton(
            icon: LucideIcons.octagon,
            isEnabled: isConnected && isSlewing,
            onTap: isConnected && isSlewing ? onStopSlew : null,
            activeColor: colors.error,
          ),
        ],
      ),
    );
  }
}

/// Compact control button for mobile view/slew controls
/// Uses 44px touch target with smaller visual appearance
class MobileControlButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final bool isActive;
  final bool isEnabled;
  final Color? activeColor;

  const MobileControlButton({
    super.key,
    required this.icon,
    this.onTap,
    this.isActive = false,
    this.isEnabled = true,
    this.activeColor,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final color = isActive
        ? (activeColor ?? colors.success)
        : ImageOverlayColors.secondary;
    final outer = _mobileTouchOuter(context) * 0.82;
    final inner = _mobileTouchInner(context);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: isEnabled ? onTap : null,
      child: SizedBox(
        width: outer,
        height: outer,
        child: Center(
          child: Container(
            width: inner,
            height: inner,
            decoration: BoxDecoration(
              color:
                  isActive ? color.withValues(alpha: 0.2) : Colors.transparent,
              borderRadius: BorderRadius.circular(SkotiqTokens.radiusInline4),
            ),
            child: Icon(
              icon,
              size: inner * 0.54,
              color: isEnabled ? color : ImageOverlayColors.divider,
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact bottom info bar for mobile
