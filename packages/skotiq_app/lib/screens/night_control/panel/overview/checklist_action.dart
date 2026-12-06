// What a "Before you start" row's button does, shared by the Overview tab
// and the phone's board before a run.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_core/providers.dart'
    show activeEquipmentProfileProvider, phd2ControllerProvider;

import '../../../../router/app_routes.dart';
import '../../../../services/android_alert_permission.dart';
import '../../../../services/connect_all_action.dart';
import '../../night_control_contracts.dart';
import '../panel_widgets.dart';

/// A row's button: its route when it has one, otherwise the in-place
/// action (the guider's Loop) or the tab that holds the device.
Future<void> runNightChecklistAction(
  BuildContext context,
  WidgetRef ref,
  ChecklistItemVm item,
) async {
  if (item.connectsProfile) {
    final profile = ref.read(activeEquipmentProfileProvider);
    if (profile != null) {
      await runConnectAllForProfile(context, ref, profile);
      return;
    }
    // No profile to connect: Equipment is where one is made.
    GoRouter.maybeOf(context)?.go(AppRoute.equipment.path);
    return;
  }
  if (item.id == ChecklistItemId.alerts) {
    await requestAndroidAlerts(ref);
    return;
  }
  final destination = item.destination;
  if (destination != null) {
    GoRouter.maybeOf(context)?.go(AppRoutes.locationOf(destination));
    return;
  }
  final tab = switch (item.id) {
    ChecklistItemId.camera ||
    ChecklistItemId.filterWheel =>
      NightPanelTab.camera,
    ChecklistItemId.focuser => NightPanelTab.focus,
    ChecklistItemId.mount => NightPanelTab.mount,
    ChecklistItemId.guider => NightPanelTab.guide,
    ChecklistItemId.solver => NightPanelTab.solve,
    ChecklistItemId.disk ||
    ChecklistItemId.weather ||
    ChecklistItemId.dawn ||
    ChecklistItemId.site ||
    ChecklistItemId.alerts =>
      null,
  };
  if (item.id == ChecklistItemId.guider) {
    var looping = false;
    await nightPanelAttempt(context, 'nightPanelErrGuiderLoop', () async {
      await ref.read(phd2ControllerProvider).loop();
      looping = true;
    });
    if (!looping || !context.mounted) return;
  }
  if (tab != null) nightOpenPanelTab(ref, tab);
}
