import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_app/app_frame.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// The themed app for what the phone shows outside the shell: the connection
/// screen and first-run setup.
class PhoneStandaloneApp extends ConsumerWidget {
  const PhoneStandaloneApp({super.key, required this.home, this.navigatorKey});

  final Widget home;
  final GlobalKey<NavigatorState>? navigatorKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = SkotiqAppLook(ref.watch(appSettingsProvider).valueOrNull);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemUiOverlayStyleFor(look.theme),
      child: MaterialApp(
        navigatorKey: navigatorKey,
        title: 'Skotiq',
        debugShowCheckedModeBanner: false,
        theme: look.theme,
        locale: look.locale,
        localizationsDelegates: SkotiqLocalizations.localizationsDelegates,
        supportedLocales: SkotiqLocalizations.supportedLocales,
        builder: (context, child) => skotiqAppFrame(
          look.scaled(context, child ?? const SizedBox.shrink()),
        ),
        navigatorObservers: skotiqNavigatorObservers(),
        home: home,
      ),
    );
  }
}

/// What the phone shows when building the app failed, with a retry that
/// starts the connection over.
class PhoneAppErrorScreen extends StatelessWidget {
  const PhoneAppErrorScreen({
    super.key,
    required this.error,
    required this.onRetry,
  });

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = SkotiqColors.of(context);
    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: EmptyState(
                icon: SkotiqIcons.error,
                title: l10n.text('mobileErrorLoadingApp'),
                body: 'Error: ${userFacingError(error)}',
                action: SkotiqButton(
                  onPressed: onRetry,
                  label: l10n.text('mobileRetry'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
