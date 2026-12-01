import 'package:flutter/material.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'night_report_panel.dart';

/// The Report of one night, top to bottom: hero master, the Night Doctor's
/// verdict, the depth curve ("How deep is deep enough?"), the ranked findings
/// ("What I fixed and found"), the project's growth ("This project over
/// time"), then whatever closes the page.
///
/// The imaging host's own review and a linked client's both render it; each
/// fills the parts from where its data lives.
class NightReportView extends StatelessWidget {
  const NightReportView({
    super.key,
    required this.report,
    required this.onEvidenceTap,
    this.banners = const [],
    required this.hero,
    this.verdictNotes = const [],
    required this.curve,
    required this.growth,
    this.footer = const [],
  });

  /// The Night Doctor's report; null while the analysis is pending.
  final NightReport? report;

  /// Opens the frames a finding blames, at frame [imageId].
  final void Function(int imageId) onEvidenceTap;

  /// Notices above the hero that explain why parts of the page are missing.
  final List<Widget> banners;
  final Widget hero;

  /// Lines under the verdict that state what it does not read.
  final List<Widget> verdictNotes;
  final Widget curve;
  final Widget growth;

  /// What follows the growth curve.
  final List<Widget> footer;

  @override
  Widget build(BuildContext context) {
    final report = this.report;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(SkotiqTokens.spaceLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...banners,
          hero,
          const SizedBox(height: SkotiqTokens.spaceLg),
          NightReportPanel(
            report: report,
            section: NightReportSection.verdict,
            onEvidenceTap: onEvidenceTap,
          ),
          ...verdictNotes,
          const SizedBox(height: SkotiqTokens.spaceLg),
          const SectionTitle(title: 'How deep is deep enough?'),
          const SizedBox(height: SkotiqTokens.spaceSm),
          curve,
          if (report != null && report.findings.isNotEmpty) ...[
            const SizedBox(height: SkotiqTokens.spaceLg),
            const SectionTitle(title: 'What I fixed and found'),
            const SizedBox(height: SkotiqTokens.spaceSm),
            NightReportPanel(
              report: report,
              section: NightReportSection.findings,
              onEvidenceTap: onEvidenceTap,
            ),
          ],
          const SizedBox(height: SkotiqTokens.spaceLg),
          const SectionTitle(title: 'This project over time'),
          const SizedBox(height: SkotiqTokens.spaceSm),
          growth,
          ...footer,
        ],
      ),
    );
  }
}
