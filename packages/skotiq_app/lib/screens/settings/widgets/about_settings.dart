import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:skotiq_core/settings.dart' show AboutRows;

import '../../../utils/snackbar_helper.dart';
import 'settings_widgets.dart';

/// Canonical public home used by both mobile and desktop About layouts.
const String kSkotiqRepositoryUrl = 'https://github.com/Scdouglas1999/Skotiq';

/// One row of the About page's link strip.
///
/// [compactLabel] is what the phone layout shows, where the buttons sit in a
/// Wrap and a long label pushes the third button onto its own line.
class AboutLink {
  final IconData icon;
  final String label;
  final String compactLabel;
  final String url;

  const AboutLink({
    required this.icon,
    required this.label,
    required this.compactLabel,
    required this.url,
  });
}

/// WHY only these three: a shipped About page must not offer a destination we
/// cannot stand behind. The project has no community chat server, so there is
/// no Discord button — an invite that lands the user in a stranger's server is
/// worse than no button at all. Documentation lives in the repository (the
/// README links `docs/index.md`); there is no docs site to point at.
const List<AboutLink> kAboutLinks = [
  AboutLink(
    icon: LucideIcons.github,
    label: 'GitHub',
    compactLabel: 'GitHub',
    url: kSkotiqRepositoryUrl,
  ),
  AboutLink(
    icon: LucideIcons.bookOpen,
    label: 'Documentation',
    compactLabel: 'Docs',
    url: '$kSkotiqRepositoryUrl/blob/main/docs/index.md',
  ),
  AboutLink(
    icon: LucideIcons.bug,
    label: 'Report an issue',
    compactLabel: 'Issues',
    url: '$kSkotiqRepositoryUrl/issues',
  ),
];

/// The license this build ships under, verbatim from the repository's LICENSE
/// file. Settings search sends both `license` and `credits` to About, so the
/// page has to actually carry them.
const String kSkotiqLicenseName = 'Skotiq Source-Available License v1.2';
const String kSkotiqCopyright = 'Copyright (c) 2025 Sean Douglas';
const String kSkotiqLicenseUrl = '$kSkotiqRepositoryUrl/blob/main/LICENSE';

/// Opens an external URL. Injected so a widget test can assert which address a
/// button actually hands to the platform rather than only that it was tapped.
typedef ExternalUrlLauncher = Future<bool> Function(Uri uri);

final aboutLinkLauncherProvider = Provider<ExternalUrlLauncher>(
  (ref) => (uri) async => await canLaunchUrl(uri) && await launchUrl(uri),
);

class AboutSettings extends ConsumerWidget {
  const AboutSettings({super.key});

  Future<void> _launchUrl(
    BuildContext context,
    WidgetRef ref,
    String url,
  ) async {
    final uri = Uri.parse(url);
    var launched = false;
    try {
      launched = await ref.read(aboutLinkLauncherProvider)(uri);
    } catch (_) {
      launched = false;
    }
    if (!launched && context.mounted) {
      context.showErrorSnackBar('Could not open $url');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = SkotiqColors.of(context);
    final appVersion = ref.watch(appVersionProvider);
    final narrow = SettingsFormScope.narrowOf(context);

    return SettingsPage(
      title: AboutRows.about.title,
      description: 'Application information',
      children: [
        Center(
          child: Column(
            children: [
              SkotiqLockup(markSize: narrow ? 28 : 32),
              const SizedBox(height: 4),
              Text(
                'Version ${appVersion.version} (build ${appVersion.buildNumber})',
                style: SkotiqTypography.body.copyWith(
                  color: colors.textSecondary,
                ),
              ),
              const SettingsGap(),
              Text(
                'Advanced astrophotography suite',
                style: SkotiqTypography.bodySm.copyWith(
                  color: colors.textMuted,
                ),
              ),
              const SettingsGap.large(),
              narrow
                  ? Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final link in kAboutLinks)
                          SettingsLinkButton(
                            icon: link.icon,
                            label: link.compactLabel,
                            onTap: () => _launchUrl(context, ref, link.url),
                            compact: true,
                          ),
                      ],
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < kAboutLinks.length; i++) ...[
                          if (i > 0) const SizedBox(width: 12),
                          SettingsLinkButton(
                            icon: kAboutLinks[i].icon,
                            label: kAboutLinks[i].label,
                            onTap: () =>
                                _launchUrl(context, ref, kAboutLinks[i].url),
                          ),
                        ],
                      ],
                    ),
              const SizedBox(height: 32),
              _LicenseCard(
                onOpenUrl: (url) => _launchUrl(context, ref, url),
              ),
              const SizedBox(height: 32),
              const _SystemInformationCard(),
            ],
          ),
        ),
      ],
    );
  }
}

/// One labeled fact in the System Information card.
class SupportFact {
  const SupportFact(this.label, this.value);

  final String label;
  final String value;
}

/// What "System Information" reports.
///
/// A support conversation opens by asking for the build number, which host the
/// app is driving and what schema its data is on — none of which Platform / OS
/// Version / Dart Version answer — so those are gathered here and the whole
/// block is copyable in one action.
///
/// Deliberately synchronous: About must render its facts on the first frame,
/// never behind a spinner. The one fact that cannot be resolved synchronously
/// (the data folder) lives in [skotiqDataFolderProvider] and is appended
/// when it arrives.
final systemInformationProvider = Provider<List<SupportFact>>((ref) {
  final facts = <SupportFact>[];

  try {
    final version = ref.watch(appVersionProvider);
    facts.add(
      SupportFact(
        'Skotiq',
        '${version.version} (build ${version.buildNumber})',
      ),
    );
  } catch (_) {
    // appVersionProvider throws when nothing overrode it (its documented
    // contract). The rest of the block is still worth reporting.
  }

  facts
    ..add(SupportFact('Platform', Platform.operatingSystem))
    ..add(SupportFact('OS version', Platform.operatingSystemVersion))
    ..add(SupportFact('Dart', Platform.version.split(' ').first));

  final hostLink = ref.watch(linkedHostLinkProvider);
  facts.add(
    SupportFact(
      'Connected to',
      hostLink != null
          ? 'imaging host ${hostLink.serverHost}'
          : 'this computer',
    ),
  );

  try {
    facts.add(
      SupportFact(
        'Database schema',
        '${ref.watch(databaseProvider).schemaVersion}',
      ),
    );
  } catch (_) {
    // No local database in this process (or none configured in a test bench).
  }

  return facts;
});

/// Where this process keeps its writable data, or null while unresolved.
///
/// Its own provider because `path_provider` is a platform channel: awaiting it
/// inside [systemInformationProvider] would put the whole card behind a
/// pending future.
final skotiqDataFolderProvider = FutureProvider<String?>((ref) async {
  try {
    return (await resolveSkotiqDataDirectory()).path;
  } catch (_) {
    // path_provider can fail on an unusual OS configuration; the rest of the
    // block is still worth showing.
    return null;
  }
});

/// The block a bug report starts with, and a one-press way to hand it over.
class _SystemInformationCard extends ConsumerWidget {
  const _SystemInformationCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = SkotiqColors.of(context);
    final dataFolder = ref.watch(skotiqDataFolderProvider).valueOrNull;
    final facts = [
      ...ref.watch(systemInformationProvider),
      if (dataFolder != null) SupportFact('Data folder', dataFolder),
    ];

    return SkotiqPanel(
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: SettingsSearchTarget(
                  title: AboutRows.systemInformation.title,
                  child: Text(
                    AboutRows.systemInformation.title,
                    style: SkotiqTypography.bodyStrong
                        .copyWith(color: colors.textPrimary),
                  ),
                ),
              ),
              SkotiqButton(
                label: 'Copy',
                icon: LucideIcons.clipboard,
                variant: ButtonVariant.secondary,
                size: ButtonSize.small,
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(
                      text:
                          facts.map((f) => '${f.label}: ${f.value}').join('\n'),
                    ),
                  );
                  if (context.mounted) {
                    context.showSuccessSnackBar('System information copied');
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 16),
          for (final fact in facts)
            SettingsInfoRow(label: fact.label, value: fact.value),
        ],
      ),
    );
  }
}

/// The license Skotiq ships under, plus the open-source credits.
///
/// Settings search has always routed `license` and `credits` to About, and
/// About carried neither: the page named a version, a tagline and three links
/// and stopped. Searching for a term that lands on exactly one destination
/// which then does not have it is the search lying about what the app knows.
class _LicenseCard extends ConsumerWidget {
  final void Function(String url) onOpenUrl;

  const _LicenseCard({required this.onOpenUrl});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = SkotiqColors.of(context);
    final appVersion = ref.watch(appVersionProvider);

    return SkotiqPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SettingsSearchTarget(
            title: AboutRows.license.title,
            child: Text(
              AboutRows.license.title,
              style: SkotiqTypography.bodyStrong
                  .copyWith(color: colors.textPrimary),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '$kSkotiqLicenseName\n$kSkotiqCopyright',
            style: SkotiqTypography.caption.copyWith(
              color: colors.textSecondary,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SkotiqButton(
                label: 'Read the license',
                icon: LucideIcons.scrollText,
                variant: ButtonVariant.secondary,
                size: ButtonSize.small,
                onPressed: () => onOpenUrl(kSkotiqLicenseUrl),
              ),
              SkotiqButton(
                label: 'Open-source licenses',
                icon: LucideIcons.package,
                variant: ButtonVariant.ghost,
                size: ButtonSize.small,
                // Flutter's own page, fed by LicenseRegistry, so the credits
                // list is the set of packages actually linked into this build
                // rather than a hand-maintained list that would drift.
                onPressed: () {
                  listBuiltInCatalogLicenses();
                  showLicensePage(
                    context: context,
                    applicationName: 'Skotiq',
                    applicationVersion:
                        'Version ${appVersion.version} (build ${appVersion.buildNumber})',
                    applicationLegalese:
                        '$kSkotiqCopyright\n$kSkotiqLicenseName',
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
