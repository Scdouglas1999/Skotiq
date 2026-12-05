import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_app/router/app_routes.dart';

/// Global weather alert banner that appears at the top of the app
/// when weather conditions reach warning or critical levels.
class WeatherAlertBanner extends ConsumerStatefulWidget {
  const WeatherAlertBanner({super.key});

  @override
  ConsumerState<WeatherAlertBanner> createState() => _WeatherAlertBannerState();
}

class _WeatherAlertBannerState extends ConsumerState<WeatherAlertBanner>
    with SingleTickerProviderStateMixin {
  late AnimationController _animationController;
  late Animation<double> _fadeAnimation;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: SkotiqTokens.durationSlow,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _animationController,
        curve: Curves.easeOut,
      ),
    );
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final safetyState = ref.watch(weatherSafetyProvider);
    final status = safetyState.status;
    // A forecast is advisory: it is shown as a warning, never as critical.
    final alertLevel = safetyState.advisoryOnly &&
            safetyState.currentAlertLevel == AlertLevel.critical
        ? AlertLevel.warning
        : safetyState.currentAlertLevel;

    // Only show the banner for warning or critical levels while the verdict
    // is unsafe, and only while weather safety is actually monitoring: with
    // the switch off there is no verdict to raise a global alert with (the
    // Weather screen's own chip already says "Not monitored"), and a cloudy
    // forecast outweighed by frames full of stars or set aside by the
    // operator is not an alert.
    final shouldShow = safetyState.monitoringEnabled &&
        (alertLevel == AlertLevel.warning ||
            alertLevel == AlertLevel.critical) &&
        status == WeatherSafetyStatus.unsafe;

    if (shouldShow) {
      _animationController.forward();
    } else {
      _animationController.reverse();
    }

    return AnimatedBuilder(
      animation: _animationController,
      builder: (context, child) {
        if (_animationController.isDismissed) {
          return const SizedBox.shrink();
        }

        return ClipRect(
          child: FadeTransition(
            opacity: _fadeAnimation,
            child: SlideTransition(
              position:
                  Tween<Offset>(begin: const Offset(0, -1), end: Offset.zero)
                      .animate(_animationController),
              child: _BannerContent(
                alertLevel: alertLevel,
                actions: safetyState.actions,
                onSnooze: () {
                  ref.read(weatherSafetyProvider.notifier).snooze(
                        const Duration(minutes: 15),
                        reason: 'Operator snoozed the weather banner',
                      );
                },
                onTap: () => context.go(AppRoute.weather.path),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BannerContent extends StatelessWidget {
  final AlertLevel alertLevel;
  final WeatherSafetyActions actions;
  final VoidCallback onSnooze;
  final VoidCallback onTap;

  const _BannerContent({
    required this.alertLevel,
    required this.actions,
    required this.onSnooze,
    required this.onTap,
  });

  String _getTitle() {
    if (actions.advisoryOnly) return 'Weather forecast';
    switch (alertLevel) {
      case AlertLevel.warning:
        return 'Weather Warning';
      case AlertLevel.critical:
        return 'Weather Critical';
      default:
        return 'Weather Alert';
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCritical = alertLevel == AlertLevel.critical;
    final colors = SkotiqColors.of(context);

    // The banner opens the Weather screen. Snooze is a button of its own,
    // which wins the tap over the banner, at the touch minimum on a phone.
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SkotiqTokens.spaceSm,
        SkotiqTokens.spaceXs,
        SkotiqTokens.spaceSm,
        0,
      ),
      child: Semantics(
        button: true,
        enabled: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: SkotiqBanner(
              tone: isCritical ? BannerTone.error : BannerTone.warning,
              icon: isCritical
                  ? LucideIcons.alertOctagon
                  : LucideIcons.alertTriangle,
              title: _getTitle(),
              message:
                  actions.reason ?? 'Adverse weather conditions detected',
              action: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: SkotiqTokens.spaceXs,
                children: [
                  SkotiqButton(
                    key: const ValueKey('weatherBanner.snooze'),
                    label: 'Snooze',
                    icon: LucideIcons.bellOff,
                    variant: ButtonVariant.secondary,
                    size: ButtonSize.small,
                    onPressed: onSnooze,
                  ),
                  ExcludeSemantics(
                    child: Icon(
                      LucideIcons.chevronRight,
                      size: SkotiqTokens.iconSm,
                      color: colors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
