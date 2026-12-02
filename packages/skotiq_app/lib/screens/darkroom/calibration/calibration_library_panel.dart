import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../services/path_picker_port.dart';
import '../../../utils/exported_file_reveal.dart';
import '../../../utils/snackbar_helper.dart';
import 'calibration_panel.dart';

String calibrationTypeLabel(CalibrationMasterType type) => switch (type) {
      CalibrationMasterType.dark => 'Dark',
      CalibrationMasterType.bias => 'Bias',
      CalibrationMasterType.flat => 'Flat',
      CalibrationMasterType.defectMap => 'Defect map',
    };

/// The calibration library: every registered master dark, bias, flat and
/// defect map, with tags, notes, sharing, deletion and library upkeep.
///
/// On a remote client the masters are the imaging computer's, read and
/// changed over its calibration-library API.
class CalibrationLibraryPanel extends ConsumerStatefulWidget {
  const CalibrationLibraryPanel({super.key});

  @override
  ConsumerState<CalibrationLibraryPanel> createState() =>
      CalibrationLibraryPanelState();
}

class CalibrationLibraryPanelState
    extends ConsumerState<CalibrationLibraryPanel> {
  static const _filters = <CalibrationMasterType?>[
    null,
    CalibrationMasterType.dark,
    CalibrationMasterType.bias,
    CalibrationMasterType.flat,
    CalibrationMasterType.defectMap,
  ];

  CalibrationMasterType? _typeFilter;
  bool _loading = true;
  Object? _error;
  List<CalibrationMasterRecord> _records = const [];

  /// Downloads of the host's master files to this computer under way, by
  /// [_key], with the fraction received.
  final Map<String, double> _downloading = {};

  /// Why a download of a master failed, by [_key].
  final Map<String, String> _downloadFailed = {};

  static String _key(CalibrationMasterRecord record) =>
      '${record.type.name}/${record.id}';

  /// Every load and edit belongs to the library it started on, which changes
  /// with the imaging host.
  late final AsyncScopes<CalibrationLibrary> _scopes = AsyncScopes(
    ref.read,
    calibrationLibraryProvider,
    alive: () => mounted,
  );

  @override
  void initState() {
    super.initState();
    // Listen to the library, not the backend: inside a backend listener the
    // library provider has not been recomputed yet and still reads as the
    // old host's.
    ref.listenManual<CalibrationLibrary>(calibrationLibraryProvider,
        (previous, next) {
      if (identical(previous, next) || !mounted) return;
      setState(() {
        _records = const [];
        _error = null;
        _loading = true;
      });
      unawaited(reload());
    });
    ref.listenManual<int>(calibrationLibraryRevisionProvider, (_, __) {
      if (mounted) unawaited(reload());
    });
    unawaited(reload());
  }

  Future<void> reload() async {
    final scope = _scopes.beginLatest();
    setState(() {
      _loading = _records.isEmpty;
      _error = null;
    });
    try {
      final records = await scope.value.listMasters();
      if (scope.isStale) return;
      setState(() {
        _records = records;
        _loading = false;
      });
    } catch (e) {
      if (scope.isStale) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _bumpRevision() =>
      ref.read(calibrationLibraryRevisionProvider.notifier).state++;

  @override

  /// A master made with the connected camera reads its gain the way that
  /// camera takes it; any other master as a gain. Masters record the camera
  /// by name (`INSTRUME`), so that is what is compared.
  ExposureSensitivity _sensitivityOf(CalibrationMasterRecord record) {
    final camera = ref.watch(cameraStateProvider);
    final name = camera.deviceName?.trim().toLowerCase();
    final made = record.cameraId?.trim().toLowerCase();
    if (name == null || name.isEmpty || made != name) {
      return const GainSensitivity();
    }
    return ref.watch(cameraSensitivityProvider);
  }

  @override
  Widget build(BuildContext context) {
    final shown = _typeFilter == null
        ? _records
        : _records.where((r) => r.type == _typeFilter).toList();
    final uiState = ref.watch(darkLibraryNotifierProvider);

    return CalibrationSection(
      title: 'Library',
      note: 'Masters the Darkroom, live calibration and the night-end build '
          'use',
      actions: [
        SkotiqIconButton(
          icon: LucideIcons.refreshCw,
          tooltip: 'Reload the library',
          size: IconButtonSize.sm,
          onPressed: _loading ? null : reload,
        ),
        _MaintenanceMenu(
          busy: uiState.isBusy,
          onCleanOrphans: () => _cleanOrphans(),
          onClear: () => _confirmClear(context),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: SkotiqTokens.spaceSm),
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentedControl(
              dense: true,
              semanticLabel: 'Master type',
              segments: [
                for (final t in _filters)
                  '${t == null ? 'All' : _plural(t)} '
                      '${t == null ? _records.length : _records.where((r) => r.type == t).length}',
              ],
              selectedIndex: _filters.indexOf(_typeFilter),
              onSelected: (i) => setState(() => _typeFilter = _filters[i]),
            ),
          ),
          if (uiState.statusMessage != null || uiState.errorMessage != null)
            Padding(
              padding: const EdgeInsets.only(top: SkotiqTokens.spaceSm),
              child: SkotiqBanner(
                tone: uiState.errorMessage != null
                    ? BannerTone.error
                    : BannerTone.info,
                title: uiState.errorMessage ?? uiState.statusMessage!,
                onDismiss: () {
                  final n = ref.read(darkLibraryNotifierProvider.notifier);
                  uiState.errorMessage != null
                      ? n.clearError()
                      : n.clearStatus();
                },
              ),
            ),
          const SizedBox(height: SkotiqTokens.spaceXs),
          ..._list(context, shown),
        ],
      ),
    );
  }

  static String _plural(CalibrationMasterType t) => switch (t) {
        CalibrationMasterType.dark => 'Darks',
        CalibrationMasterType.bias => 'Bias',
        CalibrationMasterType.flat => 'Flats',
        CalibrationMasterType.defectMap => 'Defect maps',
      };

  List<Widget> _list(
    BuildContext context,
    List<CalibrationMasterRecord> shown,
  ) {
    final colors = context.skotiqColors;
    if (_loading) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: SkotiqTokens.spaceXl),
          child: Center(child: SkotiqSpinner(size: 20)),
        ),
      ];
    }
    if (_error != null) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceMd),
          child: Row(
            children: [
              Icon(LucideIcons.alertTriangle, size: 14, color: colors.error),
              const SizedBox(width: SkotiqTokens.spaceSm),
              Expanded(
                child: Text(
                  'Could not load the calibration library: $_error',
                  style: SkotiqTypography.bodySm.copyWith(color: colors.error),
                ),
              ),
              SkotiqButton(
                label: 'Retry',
                variant: ButtonVariant.ghost,
                size: ButtonSize.small,
                onPressed: reload,
              ),
            ],
          ),
        ),
      ];
    }
    if (shown.isEmpty) {
      return [
        CalibrationEmpty(
          _records.isEmpty
              ? 'No masters yet. Built darks, bias and flats appear here, '
                  'and the Darkroom finds them by their capture settings.'
              : 'No ${_plural(_typeFilter!).toLowerCase()} in the library.',
          icon: LucideIcons.library,
        ),
      ];
    }
    final library = ref.watch(calibrationLibraryProvider);
    final out = <Widget>[];
    for (final type in CalibrationMasterType.values) {
      final ofType = shown.where((r) => r.type == type).toList();
      if (ofType.isEmpty) continue;
      out.add(CalibrationOverline('${_plural(type)} · ${ofType.length}'));
      for (var i = 0; i < ofType.length; i++) {
        final record = ofType[i];
        final download = library.masterFileDownload(record);
        out.add(
          CalibrationMasterRow(
            record: record,
            onDownload:
                download == null || _downloading.containsKey(_key(record))
                    ? null
                    : () => _download(record, download),
            downloadProgress: _downloading[_key(record)],
            downloadFailed: _downloadFailed[_key(record)],
            sensitivity: _sensitivityOf(record),
            last: i == ofType.length - 1,
            onEditTags: () => _editTags(record),
            onDelete: () => _confirmDelete(record),
            onPublish: (record.isMaster &&
                    !record.isRemote &&
                    !record.isPublished &&
                    record.type != CalibrationMasterType.defectMap)
                ? () => _publish(record)
                : null,
            onRetract: (record.isPublished && !record.isRemote)
                ? () => _retract(record)
                : null,
          ),
        );
      }
    }
    return out;
  }

  /// Saves the host's file of [record] where the operator chooses.
  Future<void> _download(
    CalibrationMasterRecord record,
    HostFileDownload download,
  ) async {
    final key = _key(record);
    final name = record.filePath == null
        ? '${calibrationTypeLabel(record.type).toLowerCase()}_${record.id}.fits'
        : p.basename(record.filePath!.replaceAll('\\', '/'));
    final target = await ref.read(pathPickerProvider).chooseExportTarget(
          suggestedName: name,
          confirmButtonText: 'Download',
        );
    if (target == null || !mounted) return;
    setState(() {
      _downloading[key] = 0;
      _downloadFailed.remove(key);
    });
    try {
      await download(
        target.path,
        onProgress: (fraction) {
          if (mounted && _downloading.containsKey(key)) {
            setState(() => _downloading[key] = fraction);
          }
        },
      );
      if (!mounted) return;
      setState(() => _downloading.remove(key));
      await revealExportedFile(context, target.path, subject: name);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading.remove(key);
        _downloadFailed[key] = 'Download failed: ${userFacingError(e)}';
      });
    }
  }

  Future<void> _cleanOrphans() async {
    await ref.read(darkLibraryNotifierProvider.notifier).cleanOrphans();
    if (!mounted) return;
    _bumpRevision();
  }

  Future<void> _confirmClear(BuildContext context) async {
    final scope = _scopes.begin();
    var deleteFiles = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Clear the dark and bias library?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Every dark and bias entry is removed from the library. '
                'Flats and defect maps are kept.',
              ),
              const SizedBox(height: SkotiqTokens.spaceMd),
              CalibrationCheckLine(
                value: deleteFiles,
                label: 'Also delete the files from disk',
                onChanged: (v) => setDialogState(() => deleteFiles = v),
              ),
            ],
          ),
          actions: [
            SkotiqButton(
              label: 'Cancel',
              variant: ButtonVariant.ghost,
              size: ButtonSize.small,
              onPressed: () => Navigator.of(ctx).pop(false),
            ),
            SkotiqButton(
              label: 'Clear',
              variant: ButtonVariant.destructive,
              size: ButtonSize.small,
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    if (scope.isStale) {
      _showMessage(
        'The imaging host changed; the library was not cleared.',
        isError: true,
      );
      return;
    }
    await ref
        .read(darkLibraryNotifierProvider.notifier)
        .clearLibrary(deleteFiles: deleteFiles);
    if (mounted) _bumpRevision();
  }

  Future<void> _editTags(CalibrationMasterRecord record) async {
    final scope = _scopes.begin();
    final tags = TextEditingController(text: record.tags.join(', '));
    final notes = TextEditingController(text: record.notes ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${calibrationTypeLabel(record.type)} #${record.id}'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SkotiqTextField(
                controller: tags,
                label: 'Tags, separated by commas',
              ),
              const SizedBox(height: SkotiqTokens.spaceMd),
              SkotiqTextField(controller: notes, label: 'Notes', maxLines: 3),
            ],
          ),
        ),
        actions: [
          SkotiqButton(
            label: 'Cancel',
            variant: ButtonVariant.ghost,
            size: ButtonSize.small,
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          SkotiqButton(
            label: 'Save',
            size: ButtonSize.small,
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );
    final tagsText = tags.text;
    final notesText = notes.text;
    tags.dispose();
    notes.dispose();
    if (saved != true) return;
    if (scope.isStale) {
      _showMessage(
        'The imaging host changed; the tags were not saved.',
        isError: true,
      );
      return;
    }
    final tagList = [
      for (final t in tagsText.split(','))
        if (t.trim().isNotEmpty) t.trim(),
    ];
    try {
      await scope.value.setTags(record.type, record.id, tagList);
      if (scope.isStale) return;
      await scope.value.setNotes(record.type, record.id, notesText);
      if (scope.isStale) return;
      await reload();
    } catch (e) {
      if (scope.isStale) return;
      _showMessage('Could not save the tags: ${userFacingError(e)}',
          isError: true);
    }
  }

  Future<void> _confirmDelete(CalibrationMasterRecord record) async {
    final scope = _scopes.begin();
    var deleteFile = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Delete this master?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${calibrationTypeLabel(record.type)} #${record.id} is '
                'removed from the library, so no build or capture uses it.',
              ),
              if (record.filePath != null) ...[
                const SizedBox(height: SkotiqTokens.spaceMd),
                CalibrationCheckLine(
                  value: deleteFile,
                  label: 'Also delete ${p.basename(record.filePath!)}',
                  onChanged: (v) => setDialogState(() => deleteFile = v),
                ),
              ],
            ],
          ),
          actions: [
            SkotiqButton(
              label: 'Cancel',
              variant: ButtonVariant.ghost,
              size: ButtonSize.small,
              onPressed: () => Navigator.of(ctx).pop(false),
            ),
            SkotiqButton(
              label: 'Delete',
              variant: ButtonVariant.destructive,
              size: ButtonSize.small,
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    if (scope.isStale) {
      _showMessage(
        'The imaging host changed; nothing was deleted.',
        isError: true,
      );
      return;
    }
    try {
      await scope.value.deleteMaster(
        record.type,
        record.id,
        deleteFile: deleteFile,
      );
      if (scope.isStale) return;
      _bumpRevision();
    } catch (e) {
      if (scope.isStale) return;
      _showMessage('Could not delete the master: ${userFacingError(e)}',
          isError: true);
    }
  }

  Future<void> _publish(CalibrationMasterRecord record) async {
    final scope = _scopes.begin();
    final consent = await _collectConsent(record);
    if (consent == null) return;
    if (scope.isStale) {
      _showMessage(
        'The imaging host changed; the master was not shared.',
        isError: true,
      );
      return;
    }
    try {
      await scope.value.publishMaster(record, consent: consent);
      if (scope.isStale) return;
      _showMessage(
        'Shared ${calibrationTypeLabel(record.type)} #${record.id} under '
        '${consent.license.wireName}.',
      );
      await reload();
    } catch (e) {
      if (scope.isStale) return;
      _showMessage('Could not share the master: ${userFacingError(e)}',
          isError: true);
    }
  }

  Future<void> _retract(CalibrationMasterRecord record) async {
    final scope = _scopes.begin();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop sharing this master?'),
        content: Text(
          'Hub members can no longer pull ${calibrationTypeLabel(record.type)} '
          '#${record.id}. Your copy stays in the library.',
        ),
        actions: [
          SkotiqButton(
            label: 'Cancel',
            variant: ButtonVariant.ghost,
            size: ButtonSize.small,
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          SkotiqButton(
            label: 'Stop sharing',
            size: ButtonSize.small,
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (scope.isStale) return;
    try {
      await scope.value.retractPublishedMaster(record);
      if (scope.isStale) return;
      _showMessage(
        'Stopped sharing ${calibrationTypeLabel(record.type)} #${record.id}.',
      );
      await reload();
    } catch (e) {
      if (scope.isStale) return;
      _showMessage('Could not stop sharing: ${userFacingError(e)}',
          isError: true);
    }
  }

  /// Download a shared master the match check surfaced into this library.
  Future<void> acceptRemote(CalibrationMasterRecord remote) async {
    final scope = _scopes.begin();
    try {
      final outcome = await scope.value.acceptSharedMaster(remote);
      if (scope.isStale) return;
      _showMessage(_acceptMessage(outcome.kind, outcome.reason));
      _bumpRevision();
    } catch (e) {
      if (scope.isStale) return;
      _showMessage('Could not pull the shared master: ${userFacingError(e)}',
          isError: true);
    }
  }

  static String _acceptMessage(String? kind, String? reason) => switch (kind) {
        'merged' => 'The shared master was added to your library.',
        'preferredLocal' =>
          'You already have an equivalent master; yours was kept.',
        'refused' => 'The shared master was refused: '
            '${reason ?? 'it failed the quality or license check'}.',
        _ => 'Finished (${kind ?? 'unknown outcome'}).',
      };

  Future<ContributionConsent?> _collectConsent(CalibrationMasterRecord record) {
    return showDialog<ContributionConsent>(
      context: context,
      builder: (_) => _ContributionConsentDialog(record: record),
    );
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    if (isError) {
      context.showErrorSnackBar(message);
    } else {
      context.showInfoSnackBar(message);
    }
  }
}

/// One master: kind, capture settings, frames, age and actions; the file,
/// tags and notes below.
class CalibrationMasterRow extends StatelessWidget {
  const CalibrationMasterRow({
    super.key,
    required this.record,
    required this.onEditTags,
    required this.onDelete,
    this.onPublish,
    this.onRetract,
    this.onDownload,
    this.downloadProgress,
    this.downloadFailed,
    this.last = false,
    this.sensitivity = const GainSensitivity(),
  });

  final CalibrationMasterRecord record;

  /// How the master's gain reads ("gain 100", "ISO 800").
  final ExposureSensitivity sensitivity;
  final VoidCallback onEditTags;
  final VoidCallback onDelete;
  final VoidCallback? onPublish;
  final VoidCallback? onRetract;

  /// Saves the host's file to this computer; null when the file is already
  /// on this computer or a download is under way.
  final VoidCallback? onDownload;

  /// The fraction of the file received, while a download is under way.
  final double? downloadProgress;

  /// Why the last download failed, or null.
  final String? downloadFailed;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final now = DateTime.now();
    final age = record.ageDays(now);
    final freshness = record.freshness(now);
    final ageColor = switch (freshness) {
      CalibrationFreshness.fresh => colors.textSecondary,
      CalibrationFreshness.aging => colors.warning,
      CalibrationFreshness.stale => colors.error,
    };
    final ageNote = switch (freshness) {
      CalibrationFreshness.fresh => 'Recent',
      CalibrationFreshness.aging => 'Getting old',
      CalibrationFreshness.stale => 'Old enough that a new one is due',
    };

    return CalibrationRow(
      last: last,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 84,
                child: Text(
                  record.type == CalibrationMasterType.flat &&
                          (record.filter?.isNotEmpty ?? false)
                      ? 'Flat ${record.filter}'
                      : calibrationTypeLabel(record.type),
                  style: SkotiqTypography.labelStrong.copyWith(
                    color: colors.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: SkotiqTokens.spaceMd),
              Expanded(
                child: Text(
                  _settings(record, sensitivity),
                  style: SkotiqTypography.monoSm.copyWith(
                    color: colors.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: SkotiqTokens.spaceMd),
              if (record.frameCount != null)
                SizedBox(
                  width: 84,
                  child: Text(
                    record.type == CalibrationMasterType.defectMap
                        ? '${record.frameCount} pixels'
                        : '${record.frameCount} frames',
                    textAlign: TextAlign.right,
                    style: SkotiqTypography.bodySm.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              const SizedBox(width: SkotiqTokens.spaceMd),
              SkotiqTooltip(
                message: ageNote,
                child: SizedBox(
                  width: 44,
                  child: Text(
                    age == 0 ? 'today' : '$age d',
                    textAlign: TextAlign.right,
                    style: SkotiqTypography.monoSm.copyWith(color: ageColor),
                  ),
                ),
              ),
              const SizedBox(width: SkotiqTokens.spaceSm),
              if (onPublish != null)
                SkotiqIconButton(
                  icon: LucideIcons.share2,
                  tooltip: 'Share on your hub',
                  size: IconButtonSize.sm,
                  onPressed: onPublish,
                ),
              if (onRetract != null)
                SkotiqIconButton(
                  icon: LucideIcons.link2Off,
                  tooltip: 'Stop sharing',
                  size: IconButtonSize.sm,
                  onPressed: onRetract,
                ),
              if (downloadProgress != null)
                SizedBox(
                  width: 44,
                  child: Text(
                    '${(downloadProgress! * 100).round()}%',
                    textAlign: TextAlign.right,
                    semanticsLabel:
                        'Downloading, ${(downloadProgress! * 100).round()}%',
                    style: SkotiqTypography.monoSm.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                )
              else if (onDownload != null)
                SkotiqIconButton(
                  icon: LucideIcons.download,
                  tooltip: 'Download to this computer',
                  size: IconButtonSize.sm,
                  onPressed: onDownload,
                ),
              SkotiqIconButton(
                icon: LucideIcons.tag,
                tooltip: 'Tags and notes',
                size: IconButtonSize.sm,
                onPressed: onEditTags,
              ),
              SkotiqIconButton(
                icon: LucideIcons.trash2,
                tooltip: 'Delete from the library',
                size: IconButtonSize.sm,
                color: colors.error,
                onPressed: onDelete,
              ),
            ],
          ),
          if (downloadFailed != null)
            Padding(
              padding: const EdgeInsets.only(
                left: 84 + SkotiqTokens.spaceMd,
                top: 2,
              ),
              child: Text(
                downloadFailed!,
                style: SkotiqTypography.caption.copyWith(color: colors.error),
              ),
            ),
          if (record.offSetPoint != null)
            Padding(
              padding: const EdgeInsets.only(
                left: 84 + SkotiqTokens.spaceMd,
                top: 2,
              ),
              child: Text(
                'Not used to calibrate: ${record.offSetPoint}.',
                style: SkotiqTypography.caption.copyWith(color: colors.warning),
              ),
            ),
          if (record.filePath != null ||
              record.tags.isNotEmpty ||
              (record.notes?.isNotEmpty ?? false))
            Padding(
              padding: const EdgeInsets.only(
                left: 84 + SkotiqTokens.spaceMd,
                top: 2,
              ),
              child: Wrap(
                spacing: SkotiqTokens.spaceSm,
                runSpacing: SkotiqTokens.spaceXs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (record.filePath != null)
                    Text(
                      p.basename(record.filePath!.replaceAll('\\', '/')),
                      style: SkotiqTypography.monoXs.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                  if (record.isPublished)
                    const SkotiqChip(label: 'Shared', tone: ChipTone.primary),
                  for (final tag in record.tags) SkotiqChip(label: tag),
                  if (record.notes?.isNotEmpty ?? false)
                    Text(
                      record.notes!,
                      style: SkotiqTypography.caption.copyWith(
                        color: colors.textSecondary,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static String _settings(
    CalibrationMasterRecord r,
    ExposureSensitivity sensitivity,
  ) {
    String secs(double v) => v == v.roundToDouble()
        ? '${v.round()} s'
        : '${v < 0.01 ? v.toStringAsFixed(3) : v.toStringAsFixed(2)} s';
    return [
      if (r.exposureSeconds != null && r.type == CalibrationMasterType.dark)
        secs(r.exposureSeconds!),
      if (r.gain != null) sensitivity.describe(r.gain!),
      if (r.offset != null && sensitivity.hasOffset) 'offset ${r.offset}',
      'bin ${r.binX}x${r.binY}',
      if (r.temperature != null) formatCelsius(r.temperature!),
      if (r.cameraId?.isNotEmpty ?? false) r.cameraId!,
    ].join(' · ');
  }
}

class _MaintenanceMenu extends StatelessWidget {
  const _MaintenanceMenu({
    required this.busy,
    required this.onCleanOrphans,
    required this.onClear,
  });

  final bool busy;
  final VoidCallback onCleanOrphans;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return SkotiqMenuButton<int>(
      tooltip: 'Library upkeep',
      icon: LucideIcons.moreHorizontal,
      size: IconButtonSize.sm,
      onSelected: busy ? null : (v) => v == 0 ? onCleanOrphans() : onClear(),
      entries: const [
        SkotiqMenuChoice(0, 'Remove entries whose files are gone'),
        SkotiqMenuChoice(1, 'Clear the dark and bias library',
            destructive: true),
      ],
    );
  }
}

class _ContributionConsentDialog extends StatefulWidget {
  const _ContributionConsentDialog({required this.record});

  final CalibrationMasterRecord record;

  @override
  State<_ContributionConsentDialog> createState() =>
      _ContributionConsentDialogState();
}

class _ContributionConsentDialogState
    extends State<_ContributionConsentDialog> {
  ContributionLicense _license = ContributionLicense.ccBy;
  final TextEditingController _attribution = TextEditingController();

  @override
  void dispose() {
    _attribution.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        'Share ${calibrationTypeLabel(widget.record.type)} #${widget.record.id}',
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Choose a reuse license. Hub members with the same camera '
              'and sensor can then pull this master.',
            ),
            const SizedBox(height: SkotiqTokens.spaceMd),
            SkotiqDropdown.of<ContributionLicense>(
              value: _license,
              options: [
                for (final l in ContributionLicense.values)
                  if (l.isShareable) l,
              ],
              labelOf: (l) => l.wireName,
              onChanged: (v) => setState(() => _license = v),
              label: 'License',
            ),
            const SizedBox(height: SkotiqTokens.spaceMd),
            SkotiqTextField(
              controller: _attribution,
              label: 'Attribution name (optional)',
            ),
          ],
        ),
      ),
      actions: [
        SkotiqButton(
          label: 'Cancel',
          variant: ButtonVariant.ghost,
          size: ButtonSize.small,
          onPressed: () => Navigator.of(context).pop(),
        ),
        SkotiqButton(
          label: 'Share',
          size: ButtonSize.small,
          onPressed: () => Navigator.of(context).pop(
            ContributionConsent(
              license: _license,
              attributionName: _attribution.text.trim().isEmpty
                  ? null
                  : _attribution.text.trim(),
              consentedAt: DateTime.now(),
            ),
          ),
        ),
      ],
    );
  }
}
