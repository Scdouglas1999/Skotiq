import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../utils/snackbar_helper.dart';
import '../../../utils/v_curve_chart_data.dart';
import '../../../widgets/activity_line.dart';
import '../../polar_alignment/polar_alignment_activity.dart';
import 'package:skotiq_core/bridge_events.dart'
    show
        InstructionProgressDetail,
        InstructionProgressDetail_Autofocus,
        InstructionProgressDetail_Exposure,
        InstructionProgressDetail_Center,
        InstructionProgressDetail_PolarAlignment,
        InstructionProgressDetail_Thermal;

part 'node_progress_panels/cooling_progress_panel.dart';
part 'node_progress_panels/autofocus_progress_panel.dart';
part 'node_progress_panels/autofocus_visuals.dart';
part 'node_progress_panels/stat_box.dart';
part 'node_progress_panels/exposure_progress_panel.dart';
part 'node_progress_panels/other_progress_panels.dart';
part 'node_progress_panels/animated_progress_bar.dart';
part 'node_progress_panels/last_known_node_progress.dart';

Widget getProgressPanelForNode({
  required SequenceNode node,
  required SkotiqColors colors,
  required double progressPercent,
  required String? progressDetail,
  InstructionProgressDetail? structuredProgressDetail,
  NodeStatus? nodeStatus,
  String? runFilter,
  NodeExposureTally? exposureTally,
}) {
  final detail = progressDetail ?? '';

  if (node is CoolCameraNode || node is WarmCameraNode) {
    return _CoolingProgressPanel(
      colors: colors,
      progressPercent: progressPercent,
      reading: structuredProgressDetail is InstructionProgressDetail_Thermal
          ? structuredProgressDetail
          : null,
      isWarming: node is WarmCameraNode,
    );
  }

  if (node is AutofocusNode) {
    return _AutofocusProgressPanel(
      colors: colors,
      progressPercent: progressPercent,
      sweepPoint:
          structuredProgressDetail is InstructionProgressDetail_Autofocus
              ? structuredProgressDetail
              : null,
    );
  }

  if (node is ExposureNode) {
    return _ExposureProgressPanel(
      colors: colors,
      progressPercent: progressPercent,
      structuredDetail: structuredProgressDetail,
      node: node,
      isComplete: nodeStatus == NodeStatus.success,
      isRunning: nodeStatus == NodeStatus.running,
      runFilter: runFilter,
      tally: exposureTally,
    );
  }

  if (node is SlewNode || node is CenterNode) {
    return _SlewProgressPanel(
      colors: colors,
      progressPercent: progressPercent,
      centering: structuredProgressDetail is InstructionProgressDetail_Center
          ? structuredProgressDetail
          : null,
      isCentering: node is CenterNode,
    );
  }

  if (structuredProgressDetail is InstructionProgressDetail_PolarAlignment) {
    return _PolarAlignmentProgressPanel(
      colors: colors,
      report: structuredProgressDetail,
      text: detail,
    );
  }

  if (node is FilterChangeNode) {
    return _FilterProgressPanel(
      colors: colors,
      progressPercent: progressPercent,
      detail: detail,
    );
  }

  return _DefaultProgressPanel(
    colors: colors,
    progressPercent: progressPercent,
    detail: detail,
  );
}
