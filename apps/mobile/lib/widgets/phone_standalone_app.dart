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
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: 16),
              Text(
                l10n.text('mobileErrorLoadingApp'),
                style: const TextStyle(
                  fontSize: SkotiqTypography.fontSize18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Error: ${userFacingError(error)}',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: SkotiqTypography.fontSize12),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: onRetry,
                child: Text(l10n.text('mobileRetry')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
