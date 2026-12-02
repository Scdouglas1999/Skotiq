import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../utils/confirm_dialog.dart';
import '../../../utils/snackbar_helper.dart';
import 'admin_only.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/utils.dart' show AsyncScope;

/// The linked imaging host's catalogs over the network (`/api/catalog/*`):
/// what is installed there, and download, verify, reload and remove for a
/// link with admin access. A freshly imaged Pi ships with no catalogs, so
/// without this a remote operator could not populate them without SSH.
class HostCatalogsSection extends ConsumerStatefulWidget {
  const HostCatalogsSection({super.key});

  @override
  ConsumerState<HostCatalogsSection> createState() =>
      _HostCatalogsSectionState();
}

/// A catalog download running on the imaging computer, as its last snapshot
/// reads.
@immutable
class _HostDownload {
  const _HostDownload({
    required this.jobId,
    this.catalog,
    this.progress,
    this.message,
    this.cancelRequested = false,
  });

  final String jobId;

  /// The catalog's wire name, when known.
  final String? catalog;

  /// 0..1, or null while the host does not know the size.
  final double? progress;
  final String? message;
  final bool cancelRequested;

  _HostDownload withSnapshot(RemoteJob job) => _HostDownload(
        jobId: jobId,
        catalog: HostCatalogs.downloadCatalogName(job) ?? catalog,
        progress: job.progress ?? progress,
        message: job.progressMessage ?? message,
        cancelRequested: cancelRequested,
      );

  _HostDownload canceling() => _HostDownload(
        jobId: jobId,
        catalog: catalog,
        progress: progress,
        message: message,
        cancelRequested: true,
      );
}

class _HostCatalogsSectionState extends ConsumerState<HostCatalogsSection> {
  List<RemoteCatalogStatus> _installed = const [];
  List<RemoteAvailableCatalog> _available = const [];
  bool _loading = false;
  Object? _actionToken;
  String? _busyAction;
  String? _busyCatalog;
  bool _confirmationOpen = false;
  String? _error;

  /// The download the host is running, started here or anywhere else.
  _HostDownload? _download;
  ProviderSubscription<HostCatalogs?>? _hostSubscription;

  /// Catalog list loads (the newest wins) and catalog actions on the host; a
  /// host change drops what the old host answers.
  late final _hostScopes = ref.backendScopes(alive: () => mounted);

  bool get _busy => _actionToken != null || _download != null;

  HostCatalogs? get _catalogs => ref.read(linkedHostCatalogsProvider);

  @override
  void initState() {
    super.initState();
    _hostSubscription = ref.listenManual<HostCatalogs?>(
      linkedHostCatalogsProvider,
      (previous, next) {
        if (identical(previous, next) || !mounted) return;
        _hostScopes.cancelAll();
        setState(() {
          _installed = const [];
          _available = const [];
          _error = null;
          _loading = next != null;
          _actionToken = null;
          _busyAction = null;
          _busyCatalog = null;
          _confirmationOpen = false;
          _download = null;
        });
        if (next != null) unawaited(_refresh());
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    _hostSubscription?.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    final load = _hostScopes.beginLatest();
    final catalogs = _catalogs;
    if (catalogs == null) {
      if (!mounted) return;
      setState(() {
        _installed = const [];
        _available = const [];
        _loading = false;
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final responses = await Future.wait<Object>([
        catalogs.getCatalogStatus(),
        catalogs.listAvailableCatalogs(),
        catalogs.runningDownloads(),
      ]);
      if (load.isStale) return;
      final status = responses[0] as RemoteCatalogStatusResponse;
      final available = responses[1] as List<RemoteAvailableCatalog>;
      final running = responses[2] as List<RemoteJob>;
      if (_download == null && _actionToken == null && running.isNotEmpty) {
        unawaited(_followHostDownload(catalogs, running.first));
      }
      setState(() {
        // The status endpoint returns every known catalog, including
        // `missing` rows. Missing rows must remain downloadable.
        _installed = status.catalogs
            .where((catalog) => catalog.status.toLowerCase() != 'missing')
            .toList(growable: false);
        _available = available;
        _loading = false;
      });
    } catch (e) {
      if (load.isStale) return;
      setState(() {
        _loading = false;
        _error = userFacingError(e);
      });
    }
  }

  bool _isCurrentAction(AsyncScope<SkotiqBackend> host, Object token) =>
      host.isCurrent && identical(_actionToken, token);

  Future<void> _run({
    required String actionLabel,
    required String successMessage,
    String? catalogName,
    String? Function()? successMessageOverride,
    required Future<void> Function(HostCatalogs catalogs, HostLink link) action,
  }) async {
    if (_busy || _confirmationOpen) return;
    final host = _hostScopes.begin();
    final catalogs = _catalogs;
    final link = ref.read(linkedHostLinkProvider);
    if (catalogs == null || link == null) return;
    final token = Object();
    setState(() {
      _actionToken = token;
      _busyAction = actionLabel;
      _busyCatalog = catalogName;
    });
    try {
      await action(catalogs, link);
      if (mounted && _isCurrentAction(host, token)) {
        final override = successMessageOverride?.call();
        if (override != null) {
          context.showInfoSnackBar(override);
        } else {
          context.showSuccessSnackBar(successMessage);
        }
      }
    } catch (e) {
      if (mounted && _isCurrentAction(host, token)) {
        context
            .showErrorSnackBar('$actionLabel failed: ${_describeFailure(e)}');
      }
    } finally {
      if (_isCurrentAction(host, token)) {
        setState(() {
          _actionToken = null;
          _busyAction = null;
          _busyCatalog = null;
        });
        await _refresh();
      }
    }
  }

  /// Mutating catalog routes are admin-scope on the imaging host; a device
  /// paired with less needs to be paired again, not a bug report.
  static String _describeFailure(Object error) {
    if (isAccessLevelRefusal(error)) {
      return 'this device is paired without admin access. Re-pair it with '
          'Admin access on the imaging computer to manage its catalogs.';
    }
    return userFacingError(error);
  }

  Future<void> _downloadCatalog(RemoteAvailableCatalog catalog) {
    var canceled = false;
    return _run(
      actionLabel: 'Download',
      successMessage: '${catalog.displayName} installed',
      catalogName: catalog.name,
      successMessageOverride: () => canceled ? 'Download canceled' : null,
      action: (catalogs, link) async {
        final host = _hostScopes.begin();
        final accepted = await catalogs.downloadCatalog(catalog.name);
        if (!mounted || host.isStale) return;
        final completed = accepted.isTerminal
            ? accepted
            : await _trackDownload(
                catalogs,
                host,
                _HostDownload(jobId: accepted.jobId, catalog: catalog.name),
              );
        if (completed.knownState == JobState.cancelled) {
          canceled = true;
          return;
        }
        if (completed.knownState != JobState.succeeded) {
          throw StateError(_jobFailure(completed));
        }
      },
    );
  }

  static String _jobFailure(RemoteJob job) {
    final detail = job.error?['message'] ?? job.error?['code'] ?? job.state;
    return 'catalog job ended ${job.state}: $detail';
  }

  /// Shows [download]'s progress until its job ends, and returns the end.
  Future<RemoteJob> _trackDownload(
    HostCatalogs catalogs,
    AsyncScope<SkotiqBackend> host,
    _HostDownload download,
  ) async {
    setState(() => _download = download);
    try {
      return await catalogs.followDownload(
        download.jobId,
        onUpdate: (snapshot) {
          if (!mounted || host.isStale) return;
          final current = _download;
          if (current == null || current.jobId != download.jobId) return;
          setState(() => _download = current.withSnapshot(snapshot));
        },
      );
    } finally {
      if (mounted && host.isCurrent && _download?.jobId == download.jobId) {
        setState(() => _download = null);
      }
    }
  }

  /// Follows a download the host was already running when this page opened,
  /// started from another client or the host's own setup.
  Future<void> _followHostDownload(HostCatalogs catalogs, RemoteJob job) async {
    final host = _hostScopes.begin();
    try {
      final completed = await _trackDownload(
        catalogs,
        host,
        _HostDownload(jobId: job.jobId).withSnapshot(job),
      );
      if (!mounted || host.isStale) return;
      if (completed.knownState == JobState.failed) {
        context.showErrorSnackBar('Download failed: ${_jobFailure(completed)}');
      }
    } catch (e) {
      if (mounted && host.isCurrent) {
        context.showErrorSnackBar('Download failed: ${_describeFailure(e)}');
      }
    }
    if (mounted && host.isCurrent) await _refresh();
  }

  Future<void> _cancelDownload() async {
    final download = _download;
    final catalogs = _catalogs;
    if (download == null || catalogs == null || download.cancelRequested) {
      return;
    }
    final host = _hostScopes.begin();
    setState(() => _download = download.canceling());
    try {
      await catalogs.cancelDownload(download.jobId);
    } catch (e) {
      if (!mounted || host.isStale) return;
      if (_download?.jobId == download.jobId) {
        setState(() => _download = download);
      }
      context.showErrorSnackBar('Cancel failed: ${_describeFailure(e)}');
    }
  }

  Future<void> _verifyCatalog(RemoteCatalogStatus catalog) {
    final label = _displayNameFor(catalog);
    String? note;
    return _run(
      actionLabel: 'Verify',
      successMessage: '${_catalogPhrase(label)} verified',
      catalogName: catalog.name,
      successMessageOverride: () => note,
      action: (catalogs, _) async {
        note = null;
        final results = await catalogs.verifyCatalog(name: catalog.name);
        final result = results[catalog.name];
        if (result == null) {
          throw StateError(
              'the imaging computer returned no verification result');
        }
        if (result.ok) return;
        // "No recorded checksum" is NOT a failed verification, and reporting
        // it as one told operators their plate-solve catalog was corrupt.
        // Catalogs installed before the installer began recording a sha256
        // sidecar have nothing to compare against, so say that instead.
        if (result.errors.length == 1 &&
            result.errors.single == 'no_expected_hash') {
          note = 'No checksum was recorded for $label when it was installed, '
              'so there is nothing to verify it against. Re-download it to '
              'record one.';
          return;
        }
        throw StateError(_describeVerifyErrors(result.errors));
      },
    );
  }

  /// Plain-English rendering of the verify error codes the host returns.
  static String _describeVerifyErrors(List<String> errors) {
    if (errors.isEmpty) return 'hash verification did not match';
    return errors
        .map(
          (code) => switch (code) {
            'hash_mismatch' =>
              'the file on the imaging computer does not match its recorded '
                  'checksum. Re-download it',
            'not_installed' =>
              'the catalog is not installed on the imaging computer',
            'no_expected_hash' =>
              'no checksum was recorded when this catalog was installed',
            _ => code,
          },
        )
        .join('; ');
  }

  Future<void> _confirmUninstall(RemoteCatalogStatus catalog) async {
    if (_busy || _confirmationOpen) return;
    final host = _hostScopes.begin();
    if (_catalogs == null) return;
    setState(() => _confirmationOpen = true);
    final bool confirmed;
    try {
      confirmed = await ConfirmDialog.show(
        context: context,
        title: 'Remove ${_catalogPhrase(_displayNameFor(catalog))}?',
        message: 'Features that depend on this catalog will stop working on '
            'the imaging computer until it is downloaded again.',
        confirmLabel: 'Remove',
        isDestructive: true,
      );
    } finally {
      if (mounted) setState(() => _confirmationOpen = false);
    }
    if (!mounted || !confirmed) return;
    if (host.isStale) {
      context.showInfoSnackBar('Rig changed; catalog removal canceled');
      return;
    }
    await _run(
      actionLabel: 'Remove',
      successMessage: '${_catalogPhrase(_displayNameFor(catalog))} removed',
      catalogName: catalog.name,
      action: (catalogs, _) => catalogs.uninstallCatalog(catalog.name),
    );
  }

  bool get _hasCatalogFiles => _installed.isNotEmpty;

  /// The product name for an installed catalog.
  ///
  /// The status endpoint identifies catalogs by wire key ('stars', 'dso',
  /// 'annotation'); the manifest right below on the same page calls the very
  /// same three things "HYG Star Database", "OpenNGC Deep Sky Objects" and
  /// "GLADE+ Galaxy Catalog". Showing both spellings on one screen left
  /// nothing connecting 'annotation' to GLADE+, including in the Remove
  /// confirmation. Fall back to the key when the manifest is unavailable.
  String _displayNameFor(RemoteCatalogStatus catalog) {
    for (final available in _available) {
      if (available.name.toLowerCase() == catalog.name.toLowerCase()) {
        final display = available.displayName.trim();
        if (display.isNotEmpty) return display;
      }
    }
    return catalog.name;
  }

  /// "<name> catalog", without saying "catalog" twice.
  ///
  /// The wire keys ('stars', 'dso') need the noun to read as English; the
  /// manifest display names ('GLADE+ Galaxy Catalog') already carry it.
  static String _catalogPhrase(String label) {
    return label.toLowerCase().contains('catalog') ? label : '$label catalog';
  }

  /// The host installs, verifies and removes catalogs only for a link with
  /// admin access; this link can still see what is installed.
  bool get _adminOnlyRefused => hostRefusesAdminOnly(ref);

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_adminOnlyRefused) ...[
          const AdminOnlyBanner(
            title: 'Catalogs are installed and removed on the imaging '
                'computer',
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
        ],
        if (_download case final download?) ...[
          _downloadProgress(colors, download),
          const SizedBox(height: SkotiqTokens.spaceMd),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text('Installed',
                  style: SkotiqTypography.buttonSm.copyWith(
                    color: colors.textSecondary,
                    fontWeight: FontWeight.w600,
                  )),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                SkotiqButton(
                  onPressed: (_loading || _busy) ? null : _refresh,
                  label: 'Refresh',
                  icon: LucideIcons.rotateCw,
                  variant: ButtonVariant.ghost,
                  size: ButtonSize.small,
                ),
                if (!_adminOnlyRefused)
                  SkotiqButton(
                    onPressed: (!_busy && _hasCatalogFiles)
                        ? () => _run(
                              actionLabel: 'Reload',
                              successMessage: 'Catalog loaders reloaded',
                              action: (catalogs, _) =>
                                  catalogs.reloadCatalogs(),
                            )
                        : null,
                    label: 'Reload',
                    icon: LucideIcons.refreshCw,
                    variant: ButtonVariant.ghost,
                    size: ButtonSize.small,
                    isLoading: _busyAction == 'Reload',
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_loading && _installed.isEmpty)
          _Info(colors: colors, icon: LucideIcons.loader, text: 'Loading…')
        else if (_installed.isEmpty)
          _Info(
              colors: colors,
              icon: LucideIcons.alertTriangle,
              text:
                  'No catalogs installed on the imaging computer. Plate-solving '
                  'needs at least one.'
                  '${_adminOnlyRefused ? '' : ' Install from the list below.'}')
        else
          for (final c in _installed) _installedTile(colors, c),
        const SizedBox(height: 16),
        Text('Available to download',
            style: SkotiqTypography.buttonSm.copyWith(
              color: colors.textSecondary,
              fontWeight: FontWeight.w600,
            )),
        const SizedBox(height: 8),
        if (_available.isEmpty)
          _Info(
              colors: colors,
              icon: LucideIcons.info,
              text: _loading
                  ? 'Loading…'
                  : 'No catalog manifest available (the imaging computer has no '
                      'download source configured).')
        else
          for (final a in _available) _availableTile(colors, a),
        if (_error != null) ...[
          const SizedBox(height: 12),
          _Info(
              colors: colors,
              icon: LucideIcons.alertTriangle,
              text: 'Error: $_error'),
        ],
      ],
    );
  }

  /// The display name for the catalog [wireName], from the manifest.
  String? _displayNameForWire(String? wireName) {
    if (wireName == null) return null;
    for (final available in _available) {
      if (available.name.toLowerCase() == wireName.toLowerCase()) {
        final display = available.displayName.trim();
        return display.isEmpty ? wireName : display;
      }
    }
    return wireName;
  }

  Widget _downloadProgress(SkotiqColors colors, _HostDownload download) {
    final name = _displayNameForWire(download.catalog);
    final progress = download.progress;
    final status = download.cancelRequested
        ? 'Canceling…'
        : download.message ??
            'Waiting for the imaging computer to start the download…';
    return SkotiqPanel(
      key: const Key('host-catalog-download'),
      padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SkotiqSpinner(size: 16, color: colors.primary),
              const SizedBox(width: SkotiqTokens.spaceSm),
              Expanded(
                child: Text(
                  name == null
                      ? 'Downloading a catalog on the imaging computer'
                      : 'Downloading ${_catalogPhrase(name)} on the imaging '
                          'computer',
                  style: SkotiqTypography.bodyStrong.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
              ),
              if (progress != null)
                Text(
                  '${(progress * 100).toStringAsFixed(0)}%',
                  style: SkotiqTypography.monoCaption.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              if (!_adminOnlyRefused) ...[
                const SizedBox(width: SkotiqTokens.spaceSm),
                SkotiqButton(
                  onPressed: download.cancelRequested ? null : _cancelDownload,
                  label: download.cancelRequested ? 'Canceling…' : 'Cancel',
                  icon: SkotiqIcons.close,
                  variant: ButtonVariant.ghost,
                  size: ButtonSize.small,
                ),
              ],
            ],
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          ClipRRect(
            borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
            child: LinearProgressIndicator(
              value: progress,
              backgroundColor: colors.border,
              valueColor: AlwaysStoppedAnimation(colors.primary),
              minHeight: 6,
            ),
          ),
          const SizedBox(height: SkotiqTokens.spaceXs),
          Text(
            status,
            style: SkotiqTypography.caption.copyWith(
              color: colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _installedTile(SkotiqColors colors, RemoteCatalogStatus c) {
    final page = CatalogPageStatus.host(c);
    final ok = page.isInstalled;
    return SkotiqPanel(
      padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(ok ? LucideIcons.checkCircle : LucideIcons.alertTriangle,
                  size: 16, color: ok ? colors.success : colors.warning),
              const SizedBox(width: 8),
              Expanded(
                child: Text(_displayNameFor(c),
                    style: SkotiqTypography.bodyStrong.copyWith(
                      color: colors.textPrimary,
                    )),
              ),
              if (!_adminOnlyRefused) ...[
                SkotiqButton(
                  onPressed: (_busy || _confirmationOpen)
                      ? null
                      : () => _verifyCatalog(c),
                  label: 'Verify',
                  variant: ButtonVariant.ghost,
                  size: ButtonSize.small,
                  isLoading: _busyAction == 'Verify' && _busyCatalog == c.name,
                ),
                SkotiqButton(
                  onPressed: (_busy || _confirmationOpen)
                      ? null
                      : () => _confirmUninstall(c),
                  label: 'Remove',
                  variant: ButtonVariant.ghost,
                  size: ButtonSize.small,
                  isLoading: _busyAction == 'Remove' && _busyCatalog == c.name,
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${c.version ?? '—'} · ${ByteFormat.size(c.sizeBytes)} · '
            '${c.objectCount != null ? '${c.objectCount} objects · ' : ''}${page.label}',
            style: SkotiqTypography.caption.copyWith(
              color: colors.textMuted,
            ),
          ),
          if (c.errors.isNotEmpty)
            Text(c.errors.join('; '),
                style: SkotiqTypography.caption.copyWith(
                  color: colors.error,
                )),
        ],
      ),
    );
  }

  Widget _availableTile(SkotiqColors colors, RemoteAvailableCatalog a) {
    final onHost = _installed
        .where((c) => c.name.toLowerCase() == a.name.toLowerCase())
        .map(CatalogPageStatus.host);
    final installed = onHost.any((c) => c.isInstalled);
    final needsRepair = !installed && onHost.any((c) => c.needsRepair);
    return SkotiqPanel(
      padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(a.displayName,
                          style: SkotiqTypography.bodyStrong.copyWith(
                            color: colors.textPrimary,
                          )),
                    ),
                    if (a.requiredForPlateSolve) ...[
                      const SizedBox(width: 6),
                      Icon(LucideIcons.star, size: 12, color: colors.warning),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                    '${a.version} · ${ByteFormat.size(a.sizeBytes)} · ${a.description}',
                    style: SkotiqTypography.caption.copyWith(
                      color: colors.textMuted,
                    )),
              ],
            ),
          ),
          if (!_adminOnlyRefused || installed) ...[
            const SizedBox(width: 8),
            SkotiqButton(
              onPressed:
                  (_busy || installed) ? null : () => _downloadCatalog(a),
              label: installed
                  ? 'Installed'
                  : needsRepair
                      ? 'Download again'
                      : 'Download',
              icon: installed ? LucideIcons.check : LucideIcons.download,
              variant: installed ? ButtonVariant.ghost : ButtonVariant.primary,
              size: ButtonSize.small,
              isLoading:
                  (_busyAction == 'Download' && _busyCatalog == a.name) ||
                      _download?.catalog == a.name,
            ),
          ],
        ],
      ),
    );
  }
}

class _Info extends StatelessWidget {
  final SkotiqColors colors;
  final IconData icon;
  final String text;

  const _Info({required this.colors, required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return SkotiqPanel(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: colors.textMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: SkotiqTypography.bodySm.copyWith(
                  color: colors.textSecondary,
                )),
          ),
        ],
      ),
    );
  }
}
