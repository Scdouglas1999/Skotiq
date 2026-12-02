import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_updater/skotiq_updater.dart';
import 'package:skotiq_core/settings.dart' show UpdatesRows;

import '../../../services/app_update.dart';
import '../../../utils/snackbar_helper.dart';
import 'about_settings.dart';
import 'machine_section.dart';
import 'settings_widgets.dart';
import 'update_source.dart';

/// Manual "is there a newer Skotiq?" check for this copy, and the way in to
/// installing one.
///
/// Shipped builds read the project's GitHub releases through the in-app
/// updater, so a check here can lead to an install instead of to a browser
/// tab. Finding an update hands off to the standard update dialog, which owns
/// download, verification and apply, including the hardware gate that refuses
/// to swap the binary mid-exposure.
class ThisMachineUpdateCard extends ConsumerStatefulWidget {
  const ThisMachineUpdateCard({super.key});

  @override
  ConsumerState<ThisMachineUpdateCard> createState() =>
      _ThisMachineUpdateCardState();
}

class _ThisMachineUpdateCardState extends ConsumerState<ThisMachineUpdateCard> {
  bool _checking = false;

  UpdateSource get _source =>
      ref.read(updateSourceProvider(SettingsMachine.here))!;

  /// Run an unthrottled check through the real updater.
  ///
  /// Startup uses the throttled path; a button labeled "Check for updates"
  /// has to actually check, or pressing it after a release lands would sit
  /// there reporting the same stale answer for hours.
  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      await _source.check();
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  /// What the check found, in the operator's terms.
  ///
  /// Never claims newer-or-older on its own: the version comparison lives in
  /// the manifest gating, and this only renders the conclusion it reached.
  String _statusLine(UpdateState state) {
    if (_checking || state.status == UpdateStatus.checking) {
      return 'Checking for updates…';
    }

    switch (state.status) {
      case UpdateStatus.checking:
        // Unreachable — the guard above takes this — but the switch stays
        // exhaustive so a new status cannot be added without deciding what
        // this card says about it.
        return 'Checking for updates…';
      case UpdateStatus.error:
        return 'Could not check for updates. '
            '${state.errorMessage ?? "The check did not finish."}';
      case UpdateStatus.available:
        final version = state.availableUpdate?.version ?? 'A new version';
        if (state.requiresManualUpgrade) {
          return 'Skotiq $version is available, but this build is too old '
              'to update in place. Download the full release and reinstall.';
        }
        return 'Skotiq $version is available.';
      case UpdateStatus.downloading:
        return 'Downloading '
            '${(state.downloadProgress * 100).toStringAsFixed(0)}%…';
      case UpdateStatus.verifying:
        return 'Verifying the download…';
      case UpdateStatus.staged:
        final version = state.availableUpdate?.version ?? 'An update';
        // Staged with a message: an install attempt was refused for a reason
        // the operator can fix (Android's install permission), and the
        // download is still ready once they have.
        final blocked = state.errorMessage;
        if (blocked != null && blocked.isNotEmpty) {
          return '$version is downloaded and ready to install. $blocked';
        }
        return '$version is downloaded and ready to install.';
      case UpdateStatus.applying:
        return 'Installing…';
      case UpdateStatus.upToDate:
        // A newer release that ships nothing for this platform is not the
        // same as being current, and must not be reported as it.
        final unavailable = state.unavailableReason;
        if (unavailable != null && unavailable.isNotEmpty) {
          return '$unavailable You are running ${state.currentVersion}.';
        }
        if (state.skippedVersion != null) {
          return 'You are running ${state.currentVersion}. '
              'Version ${state.skippedVersion} was skipped.';
        }
        return 'You are running the latest release '
            '(${state.currentVersion}).';
      case UpdateStatus.idle:
        if (!state.sourceConfigured) {
          return 'No update source is configured, so this build does not '
              'check for updates.';
        }
        // Nothing has run this launch. An earlier launch's check is on
        // record when there was one, with why it did not finish if it
        // did not; its result is not, so this says only when it ran.
        final lastCheck = state.lastCheckTime;
        if (lastCheck == null) {
          return 'No update check has run yet. '
              'Check now to look for a new version.';
        }
        final when =
            RelativeTime.ago(lastCheck, style: RelativeTimeStyle.words);
        final failure = state.errorMessage;
        if (failure != null && failure.isNotEmpty) {
          return 'The last update check, $when, did not finish: $failure '
              'Check now to try again.';
        }
        return 'Last checked for updates $when. Check now to look again.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final state = ref.watch(updateProvider);

    final isError = state.status == UpdateStatus.error;
    final busy =
        _checking || state.isBusy || state.status == UpdateStatus.checking;

    // An offered update that this build may install in place. A build below
    // the OTA minimum version is offered, but only as a manual reinstall.
    final canInstall =
        state.status == UpdateStatus.available && !state.requiresManualUpgrade;
    final isStaged = state.status == UpdateStatus.staged;
    final releasePageUrl = state.releasePageUrl;

    return SkotiqPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SettingsSearchTarget(
            title: UpdatesRows.softwareUpdate.title,
            child: Text(
              UpdatesRows.softwareUpdate.title,
              style: SkotiqTypography.bodyStrong
                  .copyWith(color: colors.textPrimary),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            _statusLine(state),
            style: SkotiqTypography.caption.copyWith(
              color: isError ? colors.error : colors.textSecondary,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SkotiqButton(
                label: 'Check for updates',
                icon: LucideIcons.refreshCw,
                variant: ButtonVariant.secondary,
                size: ButtonSize.small,
                isLoading: busy,
                onPressed: busy ? null : _check,
              ),
              if (canInstall)
                SkotiqButton(
                  label: 'Download and install',
                  icon: LucideIcons.download,
                  variant: ButtonVariant.primary,
                  size: ButtonSize.small,
                  onPressed: () => _source.download(),
                ),
              if (isStaged)
                SkotiqButton(
                  label: 'Install and restart',
                  icon: LucideIcons.refreshCw,
                  variant: ButtonVariant.primary,
                  size: ButtonSize.small,
                  onPressed: () => _source.apply(),
                ),
              if (releasePageUrl != null && releasePageUrl.isNotEmpty)
                SkotiqButton(
                  label: 'Release notes',
                  icon: LucideIcons.externalLink,
                  variant: ButtonVariant.ghost,
                  size: ButtonSize.small,
                  onPressed: () => _openLink(releasePageUrl),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _openLink(String url) async {
    final uri = Uri.parse(url);
    var launched = false;
    try {
      launched = await ref.read(aboutLinkLauncherProvider)(uri);
    } catch (_) {
      launched = false;
    }
    if (!launched && mounted) {
      context.showErrorSnackBar('Could not open $url');
    }
  }
}
