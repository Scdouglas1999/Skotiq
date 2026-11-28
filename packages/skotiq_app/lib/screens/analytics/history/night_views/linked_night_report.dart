import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart' show imagingRecordsProvider;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../../utils/snackbar_helper.dart';
import '../../../../widgets/saved_frame/saved_frame_viewer.dart';
import '../../../session_review/session_review_controller.dart'
    show GrowthPoint, ReviewBestNight;
import '../../../session_review/widgets/growth_curve_panel.dart';
import '../../../session_review/widgets/improvement_curve_panel.dart';
import '../../../session_review/widgets/night_report_panel.dart';
import '../../../settings/widgets/admin_only.dart';

/// The Report of one night on a linked client, as the imaging host's own
/// Report tab shows it: the master's preview, the Night Doctor's verdict and
/// findings, the depth curve and the project's growth, all built there. A
/// finding's frames open in the saved-frame viewer.
class LinkedNightReport extends ConsumerStatefulWidget {
  const LinkedNightReport({super.key, required this.sessionId});

  final int sessionId;

  @override
  ConsumerState<LinkedNightReport> createState() => _LinkedNightReportState();
}

class _LinkedNightReportState extends ConsumerState<LinkedNightReport> {
  Future<NightReport>? _report;
  Future<HostNightReview>? _review;

  Future<NightReport>? _fetch({bool recompute = false}) => ref
      .read(linkedHostPostSessionProvider)
      ?.getNightReport(widget.sessionId, recompute: recompute);

  Future<HostNightReview>? _fetchReview() =>
      ref.read(linkedHostPostSessionProvider)?.getNightReview(widget.sessionId);

  void _load() {
    setState(() {
      _report = _fetch();
      _review = _fetchReview();
    });
  }

  bool _analyzing = false;

  /// Has the host analyze the night again and says what came of it: the
  /// report on screen stays until the new one is in.
  Future<void> _analyzeAgain() async {
    final pending = _fetch(recompute: true);
    if (pending == null || _analyzing) return;
    final NightReport? before = await _report?.then<NightReport?>(
      (r) => r,
      onError: (Object _) => null,
    );
    setState(() => _analyzing = true);
    try {
      final after = await pending;
      if (!mounted) return;
      setState(() {
        _analyzing = false;
        _report = Future.value(after);
        _review = _fetchReview();
      });
      context.showInfoSnackBar(
        before != null && _sameReport(before, after)
            ? 'Analyzed again. Nothing changed.'
            : 'Analyzed again. The report is updated.',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _analyzing = false);
      context.showErrorSnackBar('Could not analyze the night again: $e');
    }
  }

  static bool _sameReport(NightReport a, NightReport b) =>
      a.score == b.score &&
      a.headline == b.headline &&
      a.findings.length == b.findings.length &&
      [
        for (var i = 0; i < a.findings.length; i++)
          a.findings[i].id == b.findings[i].id &&
              a.findings[i].title == b.findings[i].title,
      ].every((same) => same);

  /// Opens the frames of the finding that blamed [imageId], at that frame.
  Future<void> _openEvidence(NightReport report, int imageId) async {
    final ids = <int>{
      for (final finding in report.findings)
        if (finding.evidenceSubIds.contains(imageId)) ...finding.evidenceSubIds,
    };
    try {
      final rows = {
        for (final row in await ref
            .read(imagingRecordsProvider)
            .getImagesForSession(widget.sessionId))
          row.id: row,
      };
      final frames = [
        for (final id in ids)
          if (rows[id] case final row?)
            SavedFrameEntry(
              frame: SavedFrameRef(
                imageId: row.id,
                hostPath: row.filePath,
                capturedAt: row.capturedAt,
              ),
              title: [
                'sub ${row.id}',
                if (row.filter case final filter? when filter.isNotEmpty)
                  filter,
                QuantityFormat.exposure(row.exposureDuration, space: false),
              ].join(' · '),
              time: ClockFormat.hms(row.capturedAt.toLocal()),
              accepted: row.isAccepted,
            ),
      ];
      final at = frames.indexWhere((f) => f.frame.imageId == imageId);
      if (!mounted) return;
      if (at < 0) {
        context.showErrorSnackBar(
          'The imaging computer no longer has frame $imageId.',
        );
        return;
      }
      await SavedFrameViewer.show(context, frames: frames, initialIndex: at);
    } catch (e) {
      if (mounted) {
        context.showErrorSnackBar('Could not open the frames: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    switch (ref.watch(hostAdminAccessProvider)) {
      case AsyncValue(valueOrNull: false):
        return const Padding(
          padding: EdgeInsets.all(SkotiqTokens.spaceLg),
          child: EmptyState(
            icon: SkotiqIcons.device,
            title: 'The report takes an admin link',
            body: adminOnlyAdvice,
          ),
        );
      case AsyncValue(valueOrNull: true):
        _report ??= _fetch();
        _review ??= _fetchReview();
      case AsyncValue(hasError: true):
        return EmptyState(
          icon: SkotiqIcons.device,
          title: 'Could not read the imaging computer',
          body: 'The night report shows here once it answers.',
          action: SkotiqButton(
            label: 'Retry',
            variant: ButtonVariant.secondary,
            onPressed: () => ref.invalidate(hostAdminAccessProvider),
          ),
        );
      case _:
        return const Center(
          child: SkotiqMark(motion: SkotiqMarkMotion.loading, size: 36),
        );
    }
    return FutureBuilder<NightReport>(
      future: _report,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Padding(
            padding: const EdgeInsets.all(SkotiqTokens.spaceLg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                EmptyState(
                  icon: SkotiqIcons.device,
                  title: 'Could not read the night report',
                  body: '${snapshot.error}',
                ),
                SkotiqButton(
                  label: 'Retry',
                  variant: ButtonVariant.secondary,
                  onPressed: _load,
                ),
              ],
            ),
          );
        }
        final report = snapshot.data;
        if (report == null) {
          return const Center(
            child: SkotiqMark(motion: SkotiqMarkMotion.loading, size: 36),
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.all(SkotiqTokens.spaceLg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ReviewParts(
                review: _review,
                builder: (review) => _Hero(review: review),
              ),
              const SizedBox(height: SkotiqTokens.spaceLg),
              NightReportPanel(
                report: report,
                section: NightReportSection.verdict,
                onEvidenceTap: (id) => _openEvidence(report, id),
              ),
              const SizedBox(height: SkotiqTokens.spaceLg),
              const SectionTitle(title: 'How deep is deep enough?'),
              const SizedBox(height: SkotiqTokens.spaceSm),
              _ReviewParts(
                review: _review,
                builder: (review) =>
                    ImprovementCurvePanel(curve: review?.curve),
              ),
              if (report.findings.isNotEmpty) ...[
                const SizedBox(height: SkotiqTokens.spaceLg),
                const SectionTitle(title: 'What I fixed and found'),
                const SizedBox(height: SkotiqTokens.spaceSm),
                NightReportPanel(
                  report: report,
                  section: NightReportSection.findings,
                  onEvidenceTap: (id) => _openEvidence(report, id),
                ),
              ],
              const SizedBox(height: SkotiqTokens.spaceLg),
              const SectionTitle(title: 'This project over time'),
              const SizedBox(height: SkotiqTokens.spaceSm),
              _ReviewParts(
                review: _review,
                builder: (review) => GrowthCurvePanel(
                  points: [
                    for (final p
                        in review?.growth ?? const <IntegrationGrowthPoint>[])
                      GrowthPoint.fromCore(p),
                  ],
                  best: switch (review?.bestNight) {
                    final best? => ReviewBestNight.fromCore(best),
                    null => null,
                  },
                ),
              ),
              const SizedBox(height: SkotiqTokens.spaceMd),
              Align(
                alignment: Alignment.centerLeft,
                child: SkotiqButton(
                  label: 'Analyze again',
                  variant: ButtonVariant.secondary,
                  size: ButtonSize.small,
                  isLoading: _analyzing,
                  onPressed: _analyzing ? null : _analyzeAgain,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A part of the Report read from the host's review of the night; built
/// with null until it answers, or when it could not be read.
class _ReviewParts extends StatelessWidget {
  const _ReviewParts({required this.review, required this.builder});

  final Future<HostNightReview>? review;
  final Widget Function(HostNightReview? review) builder;

  @override
  Widget build(BuildContext context) => FutureBuilder<HostNightReview>(
        future: review,
        builder: (context, snapshot) => builder(snapshot.data),
      );
}

/// The reviewed master's preview, drawn from the PNG the host serves by the
/// master's id; the line the host's own Report tab shows when there is none.
class _Hero extends ConsumerStatefulWidget {
  const _Hero({required this.review});

  final HostNightReview? review;

  @override
  ConsumerState<_Hero> createState() => _HeroState();
}

class _HeroState extends ConsumerState<_Hero> {
  Future<Uint8List>? _png;
  int? _masterId;

  @override
  Widget build(BuildContext context) {
    final review = widget.review;
    final masterId = review?.masterId;
    if (review == null) return const SizedBox.shrink();
    if (masterId == null || !review.hasPreview) {
      return const SkotiqPanel(
        padding: EdgeInsets.all(SkotiqTokens.spaceLg),
        child: EmptyState(
          icon: SkotiqIcons.image,
          title: 'No finished master yet',
          body: 'Masters are built in the Darkroom on the imaging computer. '
              'Once one is, it appears here.',
        ),
      );
    }
    if (_masterId != masterId) {
      _masterId = masterId;
      _png =
          ref.read(linkedHostPostSessionProvider)?.getMasterPreview(masterId);
    }
    return SkotiqPanel(
      key: const ValueKey('linkedNightReport.hero'),
      padding: EdgeInsets.zero,
      child: SizedBox(
        height: 320,
        child: FutureBuilder<Uint8List>(
          future: _png,
          builder: (context, snapshot) => switch (snapshot) {
            AsyncSnapshot(:final Uint8List data) => Image.memory(
                data,
                fit: BoxFit.contain,
                gaplessPlayback: true,
              ),
            AsyncSnapshot(hasError: true) => const EmptyState(
                icon: SkotiqIcons.imageOff,
                title: 'Could not read the master preview',
              ),
            _ => const Center(
                child: SkotiqMark(motion: SkotiqMarkMotion.loading, size: 28),
              ),
          },
        ),
      ),
    );
  }
}
