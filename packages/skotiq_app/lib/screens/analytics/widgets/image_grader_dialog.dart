// Image Grader: bulk frame rejection by per-frame quality thresholds.
//
// This is the "drag-the-bar to reject everything above HFR 2.8 / star count
// below 60" feature that SGP users love and that NINA's Auto-Focus After
// only approximates. The sequencer's grader reviews the frames again as the
// user moves sliders; one Apply press commits that preview.
//
// Important: this never *deletes* image files — it only flips the database
// `isAccepted` flag (with a rejection reason). Acceptance restoration is
// a single tap on the rejected card.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../utils/authority_bound_dialog.dart';
import '../analytics_screen.dart' show dbSessionImagesProvider;
import 'package:skotiq_core/utils.dart' show SampleStats;

part 'image_grader_dialog_parts/_threshold_controls.dart';

typedef ImageGraderPsfMetric = ({double? fwhm, double? eccentricity});

/// Load the PSF metrics used by the grader from the authoritative host.
///
/// A mobile companion has its own (normally empty) local database, so reading
/// [ScienceDao] there silently disables the FWHM and eccentricity rules. The
/// network backend already exposes the host's session science products; local
/// mode continues to read Drift directly.
Future<Map<int, ImageGraderPsfMetric>> loadImageGraderPsfMetrics({
  required ScienceProducts products,
  required List<DbCapturedImage> frames,
  int? sessionId,
}) async {
  final frameIds = frames.map((frame) => frame.id).toSet();
  final tiles = sessionId != null
      ? await products.getPsfTilesForSession(sessionId)
      : await products.getAllSessionlessPsfTiles();

  final grouped = <int, List<PsfFieldTileRow>>{};
  for (final tile in tiles) {
    final imageId = tile.capturedImageId;
    if (imageId == null || !frameIds.contains(imageId)) continue;
    grouped.putIfAbsent(imageId, () => []).add(tile);
  }

  final result = <int, ImageGraderPsfMetric>{};
  for (final entry in grouped.entries) {
    final fwhms = <double>[];
    final eccentricities = <double>[];
    for (final tile in entry.value) {
      if (tile.starCount <= 0) continue;
      if (tile.medianFwhm.isFinite && tile.medianFwhm > 0) {
        fwhms.add(tile.medianFwhm);
      }
      if (tile.medianEccentricity.isFinite && tile.medianEccentricity > 0) {
        eccentricities.add(tile.medianEccentricity);
      }
    }
    final fwhm = _imageGraderMedian(fwhms);
    final eccentricity = _imageGraderMedian(eccentricities);
    if (fwhm != null || eccentricity != null) {
      result[entry.key] = (fwhm: fwhm, eccentricity: eccentricity);
    }
  }
  return result;
}

double? _imageGraderMedian(List<double> values) => SampleStats.median(values);

FrameGradeRules resolveImageGraderRules(
  ScienceSettings settings,
  List<DbCapturedImage> frames,
) {
  final persisted = settings.resolvedFrameGradeRules();
  return persisted.isEmpty ? FrameGradeRules.suggestFrom(frames) : persisted;
}

class ImageGraderDialog extends ConsumerStatefulWidget {
  final List<DbCapturedImage> frames;
  final int? sessionId;

  const ImageGraderDialog({
    super.key,
    required this.frames,
    this.sessionId,
  });

  static Future<int?> show(
    BuildContext context, {
    required List<DbCapturedImage> frames,
    int? sessionId,
  }) {
    return showDialog<int>(
      context: context,
      builder: (_) => ImageGraderDialog(frames: frames, sessionId: sessionId),
    );
  }

  @override
  ConsumerState<ImageGraderDialog> createState() => _ImageGraderDialogState();
}

class _ImageGraderDialogState extends ConsumerState<ImageGraderDialog>
    with HostBoundDialogState<ImageGraderDialog> {
  @override
  String? get hostChangedMessage => null;

  FrameGradeRules _rules = const FrameGradeRules();
  bool _rulesLoading = true;
  String? _rulesError;
  bool _applying = false;
  String? _applyError;

  /// Per-frame field medians from the science PSF tiles. FWHM and
  /// eccentricity are not persisted on captured_images, so the grader
  /// sources them here — same data the capture-time auto-grader uses, so
  /// the preview and the automatic path can never disagree. Frames without
  /// PSF products simply have no entry and skip those rules.
  Map<int, ImageGraderPsfMetric> _psfMetricsByImage = const {};
  bool _psfMetricsLoading = true;
  String? _psfMetricsError;

  /// The grader's answer for the rules and metrics on screen: each failing
  /// frame's id with its reason. Null while that answer is pending or failed.
  Map<int, String>? _reviewed;
  String? _reviewError;
  int _reviewGeneration = 0;
  Timer? _reviewDebounce;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRules());
    unawaited(_loadPsfMetrics());
  }

  @override
  void dispose() {
    _reviewDebounce?.cancel();
    super.dispose();
  }

  /// Asks the grader again for the current rules and metrics; an answer for
  /// anything older is dropped. [debounce] waits for a dragged slider to rest.
  void _review({bool debounce = false}) {
    _reviewDebounce?.cancel();
    final generation = ++_reviewGeneration;
    _reviewed = null;
    _reviewError = null;
    if (debounce) {
      _reviewDebounce = Timer(
        const Duration(milliseconds: 150),
        () => unawaited(_runReview(generation)),
      );
    } else {
      unawaited(_runReview(generation));
    }
  }

  Future<void> _runReview(int generation) async {
    try {
      final reviewed = await _rules.review(
        ref.read(frameReviewProvider),
        widget.frames,
        psfMetrics: _psfMetricsByImage,
      );
      if (!host.isCurrent || generation != _reviewGeneration) return;
      setState(() => _reviewed = reviewed);
    } catch (error) {
      if (!host.isCurrent || generation != _reviewGeneration) return;
      setState(() => _reviewError = userFacingError(error));
    }
  }

  Future<void> _loadRules() async {
    if (_rulesError != null) {
      ref.invalidate(scienceSettingsProvider);
    }
    if (!_rulesLoading) {
      setState(() {
        _rulesLoading = true;
        _rulesError = null;
      });
    }
    try {
      final settings = await ref.read(scienceSettingsProvider.future);
      if (mounted) {
        setState(() {
          _rules = resolveImageGraderRules(settings, widget.frames);
          _rulesLoading = false;
          _review();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _rulesLoading = false;
          _rulesError = userFacingError(error);
        });
      }
    }
  }

  Future<void> _loadPsfMetrics() async {
    if (!_psfMetricsLoading) {
      setState(() {
        _psfMetricsLoading = true;
        _psfMetricsError = null;
      });
    }
    try {
      final result = await loadImageGraderPsfMetrics(
        products: ref.read(scienceProductsProvider),
        frames: widget.frames,
        sessionId: widget.sessionId,
      );
      if (host.isCurrent) {
        setState(() {
          _psfMetricsByImage = result;
          _psfMetricsLoading = false;
          _review();
        });
      }
    } catch (error) {
      if (host.isCurrent) {
        setState(() {
          _psfMetricsLoading = false;
          _psfMetricsError = userFacingError(error);
        });
      }
    }
  }

  /// The frames the grader rejects, in the session's order, or null while
  /// its answer is pending or failed.
  ({
    int rejected,
    int accepted,
    List<({DbCapturedImage frame, String reason})> rejections
  })? _preview() {
    final reviewed = _reviewed;
    if (reviewed == null) return null;
    final rejections = [
      for (final f in widget.frames)
        if (reviewed[f.id] case final reason?) (frame: f, reason: reason),
    ];
    return (
      rejected: rejections.length,
      accepted: widget.frames.length - rejections.length,
      rejections: rejections,
    );
  }

  Future<void> _apply() async {
    if (_applying) return;
    final preview = _preview();
    if (preview == null) return;
    if (preview.rejections.isEmpty) {
      Navigator.of(context).pop(0);
      return;
    }
    setState(() {
      _applying = true;
      _applyError = null;
    });
    try {
      await ref
          .read(scienceSettingsProvider.notifier)
          .setFrameGradeRules(_rules);
      if (host.isStale) return;
      final repo = ref.read(imagingRecordsProvider);
      for (final r in preview.rejections) {
        if (host.isStale) return;
        await repo.rejectImage(r.frame.id, r.reason);
        if (host.isStale) return;
      }
      if (!mounted) return;
      ref.invalidate(dbSessionImagesProvider);
      Navigator.of(context).pop(preview.rejected);
    } catch (e) {
      if (host.isStale) return;
      setState(() {
        _applying = false;
        _applyError = userFacingError(e);
      });
    }
  }

  String _activeRuleSummary() {
    final parts = <String>[
      if (_rules.maxHfr != null) 'HFR ≤ ${_rules.maxHfr!.toStringAsFixed(2)}',
      if (_rules.maxFwhm != null)
        'FWHM ≤ ${_rules.maxFwhm!.toStringAsFixed(2)}',
      if (_rules.maxEccentricity != null)
        'ecc ≤ ${_rules.maxEccentricity!.toStringAsFixed(2)}',
      if (_rules.minStars != null) 'stars ≥ ${_rules.minStars}',
      if (_rules.maxGuidingRmsTotalArcsec != null)
        'RMS ≤ ${_rules.maxGuidingRmsTotalArcsec!.toStringAsFixed(2)} px',
    ];
    return parts.isEmpty ? 'No active rules' : parts.join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final preview = _preview();
    final frameCount = widget.frames.length;
    return SkotiqDialog(
      title: 'Image grader',
      icon: LucideIcons.sliders,
      width: 720,
      height: 640,
      closeEnabled: !_applying,
      actions: [
        SkotiqButton(
          onPressed: _applying ? null : () => Navigator.of(context).pop(),
          label: 'Cancel',
          variant: ButtonVariant.ghost,
        ),
        SkotiqButton(
          onPressed: _rulesLoading ||
                  _rulesError != null ||
                  preview == null ||
                  preview.rejected == 0
              ? null
              : _apply,
          isLoading: _applying,
          label: switch (preview?.rejected) {
            null when _reviewError != null => 'Review failed',
            null => 'Reviewing frames…',
            0 => 'Nothing to reject',
            final rejected =>
              'Reject $rejected frame${rejected == 1 ? "" : "s"}',
          },
        ),
      ],
      // The dialog owns its scrolling: the list of frames about to be rejected
      // is pinned above the footer and scrolls inside its own box. Left in the
      // dialog's single scroll view it opened below the fold, half-hidden
      // behind the "Reject N frames" bar, so the confirmation list for a
      // destructive action was something the user had to go looking for.
      scrollableBody: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Mark frames as rejected when they exceed any threshold below. '
                    'Nothing is deleted: rejection can be undone per frame.',
                    style: SkotiqTypography.caption
                        .copyWith(color: colors.textSecondary),
                  ),
                  const SizedBox(height: SkotiqTokens.spaceXs),
                  Text(
                    '$frameCount frame${frameCount == 1 ? "" : "s"} loaded',
                    style: SkotiqTypography.captionSm
                        .copyWith(color: colors.textMuted),
                  ),
                  if (_rulesLoading) ...[
                    const SizedBox(height: SkotiqTokens.spaceSm),
                    Text(
                      'Loading saved grading rules…',
                      style: SkotiqTypography.captionSm.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                  ] else if (_rulesError != null) ...[
                    const SizedBox(height: SkotiqTokens.spaceSm),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Saved grading rules could not be loaded. Applying is '
                            'disabled to protect the existing settings.',
                            style: SkotiqTypography.captionSm.copyWith(
                              color: colors.error,
                            ),
                          ),
                        ),
                        TextButton(
                            onPressed: _loadRules, child: const Text('Retry')),
                      ],
                    ),
                  ],
                  const SizedBox(height: SkotiqTokens.spaceMd + 2),
                  _ThresholdSliders(
                    colors: colors,
                    rules: _rules,
                    frames: widget.frames,
                    psfMetricsByImage: _psfMetricsByImage,
                    onChanged: (next) => setState(() {
                      _rules = next;
                      _review(debounce: true);
                    }),
                  ),
                  if (_psfMetricsLoading) ...[
                    const SizedBox(height: SkotiqTokens.spaceSm),
                    Text(
                      'Loading FWHM and eccentricity measurements…',
                      style: SkotiqTypography.captionSm.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                  ] else if (_psfMetricsError != null) ...[
                    const SizedBox(height: SkotiqTokens.spaceSm),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'FWHM and eccentricity are unavailable. Those rules will '
                            'not be applied until the measurements load.',
                            style: SkotiqTypography.captionSm.copyWith(
                              color: colors.warning,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _loadPsfMetrics,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: SkotiqTokens.spaceMd),
                  _PreviewSummary(
                    colors: colors,
                    rejected: preview?.rejected,
                    accepted: preview?.accepted,
                    activeRules: _activeRuleSummary(),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          if (preview != null)
            _RejectionList(colors: colors, rejections: preview.rejections)
          else if (_reviewError != null)
            Row(
              children: [
                Expanded(
                  child: Text(
                    'The frames could not be reviewed: $_reviewError',
                    style: SkotiqTypography.caption.copyWith(
                      color: colors.error,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(_review),
                  child: const Text('Retry'),
                ),
              ],
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(
                vertical: SkotiqTokens.spaceMd + 2,
              ),
              child: Text(
                'Reviewing frames…',
                style: SkotiqTypography.caption.copyWith(
                  color: colors.textMuted,
                ),
              ),
            ),
          if (_applyError != null) ...[
            const SizedBox(height: SkotiqTokens.spaceSm),
            Text(
              _applyError!,
              style: SkotiqTypography.caption.copyWith(color: colors.error),
            ),
          ],
        ],
      ),
    );
  }
}
