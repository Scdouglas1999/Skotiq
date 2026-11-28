import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../session_review/widgets/night_report_panel.dart';
import '../../../settings/widgets/admin_only.dart';

/// The Report of one night on a linked client: the Night Doctor report the
/// imaging host's own Report tab shows, built there from its subs.
///
/// The master preview, the depth and growth curves and the frame evidence
/// stay on the imaging computer.
class LinkedNightReport extends ConsumerStatefulWidget {
  const LinkedNightReport({super.key, required this.sessionId});

  final int sessionId;

  @override
  ConsumerState<LinkedNightReport> createState() => _LinkedNightReportState();
}

class _LinkedNightReportState extends ConsumerState<LinkedNightReport> {
  Future<NightReport>? _report;

  Future<NightReport>? _fetch({bool recompute = false}) => ref
      .read(linkedHostPostSessionProvider)
      ?.getNightReport(widget.sessionId, recompute: recompute);

  void _load({bool recompute = false}) {
    setState(() {
      _report = _fetch(recompute: recompute);
    });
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
              NightReportPanel(
                report: report,
                section: NightReportSection.verdict,
              ),
              if (report.findings.isNotEmpty) ...[
                const SizedBox(height: SkotiqTokens.spaceLg),
                const SectionTitle(title: 'What I fixed and found'),
                const SizedBox(height: SkotiqTokens.spaceSm),
                NightReportPanel(
                  report: report,
                  section: NightReportSection.findings,
                ),
              ],
              const SizedBox(height: SkotiqTokens.spaceLg),
              Text(
                'The finished master, the depth and growth curves and the '
                'frames behind each finding are on the imaging computer.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: SkotiqTokens.spaceMd),
              Align(
                alignment: Alignment.centerLeft,
                child: SkotiqButton(
                  label: 'Analyze again',
                  variant: ButtonVariant.secondary,
                  size: ButtonSize.small,
                  onPressed: () => _load(recompute: true),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
