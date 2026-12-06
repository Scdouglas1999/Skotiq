// The shared vocabulary of the Tonight night-control screen.
//
// Nothing here reads a provider or a device. The view models sit in the part
// files under `contracts/`; import this file only.
//
// Two rules hold for every type below:
//  * a field the screen cannot honestly know is nullable, and null renders
//    as a dash or leaves the row out. No field defaults to 0;
//  * copy that a provider produces (it has no BuildContext) travels as a
//    [NightText], which the widget resolves against [SkotiqLocalizations].
//    Keys go into both the `en` and `es` maps of translations.dart.
//
// skotiq_ui cannot import this app, so the kit widgets (NightTimelineStrip,
// SeriesChart, MetricGrid, PanelTabStrip) take their own plain types and the
// screen maps the view models onto them. Colors resolve inside the widgets
// from `SkotiqColors` / `SkotiqChartColors`, never from the caller.

import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart' show MetricGridTone, SeriesChartTone;

import '../../services/night_actions/night_action_api.dart';
import '../../services/night_actions/night_text.dart';
import '../../services/run_control/run_control.dart';

export '../../services/night_actions/night_action_api.dart';
export '../../services/night_actions/night_text.dart';
export '../../services/run_control/run_control.dart'
    show NightRunPhase, NightRunPhaseFacts, RunControl;

part 'contracts/plan_models.dart';
part 'contracts/session_models.dart';

/// The right panel's tabs, in display order.
enum NightPanelTab { overview, camera, focus, mount, guide, solve }

extension NightPanelTabLabel on NightPanelTab {
  /// The tab's name in translations.dart.
  String get labelKey => switch (this) {
        NightPanelTab.overview => 'nightPanelTabOverview',
        NightPanelTab.camera => 'nightPanelTabCamera',
        NightPanelTab.focus => 'nightPanelTabFocus',
        NightPanelTab.mount => 'nightPanelTabMount',
        NightPanelTab.guide => 'nightPanelTabGuide',
        NightPanelTab.solve => 'nightPanelTabSolve',
      };
}

/// The panel tab an action-bar button selects when pressed.
/// Automatic events never switch tabs.
extension ManualActionPanelTab on ManualActionId {
  NightPanelTab get panelTab => switch (this) {
        ManualActionId.snapshot || ManualActionId.loop => NightPanelTab.camera,
        ManualActionId.cooler => NightPanelTab.camera,
        ManualActionId.autofocus => NightPanelTab.focus,
        ManualActionId.solve ||
        ManualActionId.solveSync ||
        ManualActionId.center =>
          NightPanelTab.solve,
        ManualActionId.dither => NightPanelTab.guide,
        ManualActionId.flip || ManualActionId.tracking => NightPanelTab.mount,
      };
}

/// The selected right-panel tab. In memory only, so it survives navigation
/// away from Tonight and back, and resets when the app restarts.
final nightPanelTabProvider =
    StateProvider<NightPanelTab>((ref) => NightPanelTab.overview);

/// Counts the operator's requests to see the panel. In the single column
/// the panel sits below the frame, so opening a tab from elsewhere on the
/// page scrolls it into view.
final nightPanelRevealProvider = StateProvider<int>((ref) => 0);

/// The last [nightPanelRevealProvider] count the screen acted on. A request
/// made from another screen (the command palette) comes before Tonight is
/// built; the phone's board opens the panel for it when it mounts.
final nightPanelRevealSeenProvider = StateProvider<int>((ref) => 0);

/// Opens [tab] for the operator and brings the panel into view.
void nightOpenPanelTab(WidgetRef ref, NightPanelTab tab) {
  ref.read(nightPanelTabProvider.notifier).state = tab;
  ref.read(nightPanelRevealProvider.notifier).state++;
}
