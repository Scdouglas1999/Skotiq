import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'widgets/guide_settle_settings.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_app/widgets/phd2_connection_dialog.dart';
import 'package:skotiq_app/screens/guiding/widgets/guide_controls_panel.dart';
import 'package:skotiq_app/screens/guiding/widgets/guide_target_display.dart';
import 'package:skotiq_app/screens/guiding/phd2_helper.dart';
import 'package:skotiq_app/utils/confirm_dialog.dart';
import '../../tours/tour_target.dart';
import 'widgets/brain_settings_panel.dart';
import 'widgets/guide_graph_advanced.dart';
import '../../widgets/builtin_guider_config_form.dart';
import '../../widgets/guide_star_view.dart';
import '../../localization/skotiq_localizations.dart';
import '../../utils/guide_distance.dart';
import '../../utils/guider_state_label.dart';
import '../../router/app_routes.dart';
import '../../utils/snackbar_helper.dart';

part 'guiding_screen_parts/actions.dart';
part 'guiding_screen_parts/sections.dart';
part 'guiding_screen_parts/wide_layout.dart';
part 'guiding_screen_parts/narrow_layout.dart';

/// Full guiding interface (06 §Guiding).
///
/// A [PageHeader] over three columns: the guide star, the target display and
/// star statistics on the left; the guide graph in the middle; the controls,
/// calibration and Brain settings in a [SidePanel] on the right. Below the
/// shell's layout breakpoint the columns reflow to the graph over a tabbed
/// body whose tabs live in the page header.
class GuidingScreen extends ConsumerStatefulWidget {
  const GuidingScreen({super.key});

  @override
  ConsumerState<GuidingScreen> createState() => _GuidingScreenState();
}

class _GuidingScreenState extends ConsumerState<GuidingScreen>
    with SingleTickerProviderStateMixin {
  GraphTimeScale _timeScale = GraphTimeScale.fiveMinutes;
  GraphYScale _yScale = GraphYScale.two;

  /// The side panel shows the guider's own settings: PHD2's Brain, or the
  /// built-in guider's settings.
  bool _showSettingsPanel = false;

  late TabController _tabController;

  /// True when the viewport cannot hold the three columns.
  ///
  /// Two ways in: a phone in either orientation, and a window narrower than
  /// the three columns, where 224 + 300 of fixed columns plus the gutters
  /// leave the graph a sliver and a sliver of a plot is worse than a reflow.
  bool _isNarrowViewport(BuildContext context) {
    return ShellLayout.of(context).isPhone ||
        MediaQuery.sizeOf(context).width <
            _GuidingWideLayout._threeColumnMinWidth;
  }

  void _selectTab(int index) {
    _tabController.index = index;
    setState(() {});
  }

  void _toggleSettingsPanel() =>
      setState(() => _showSettingsPanel = !_showSettingsPanel);

  void _setTimeScale(GraphTimeScale scale) =>
      setState(() => _timeScale = scale);

  void _setYScale(GraphYScale scale) => setState(() => _yScale = scale);

  /// The built-in guider's settings: the Settings tab on a narrow viewport,
  /// the side panel otherwise.
  void _showBuiltinSettings(bool narrow) {
    if (narrow) {
      _selectTab(_GuidingNarrowLayout._settingsTab);
    } else {
      setState(() => _showSettingsPanel = true);
    }
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: _GuidingNarrowLayout._narrowTabs.length,
      vsync: this,
    );
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final isConnected = ref.watch(phd2ConnectedProvider);
    final phd2State = ref.watch(phd2StateProvider);
    final guideStats = ref.watch(guideStatsProvider);

    ref.watch(phd2ControllerProvider);
    final settingsAsync = ref.watch(appSettingsProvider);

    // A phone is a phone in either orientation — a large phone held in
    // landscape is ~932 px wide yet must NOT get the three columns (they
    // overflow). Branch on the shortest side so portrait AND landscape phones
    // both take the reflowed layout, and on the shell breakpoint so a narrow
    // desktop window reflows too.
    final narrow = _isNarrowViewport(context);
    // PageHeader gives the tabs their own row only below ITS breakpoint. A
    // phone in landscape (844 x 390) is above that yet still takes the
    // reflowed body, and squeezing the tab strip into the header row there
    // scrolls the last tab out of reach — so it gets the `bottom` slot.
    final headerIsNarrow = ShellLayout.of(context).narrowWindow;

    return Scaffold(
      // Connection/settings inputs live in modal dialogs that handle their
      // own IME insets. Resizing the complex guiding dashboard behind the
      // modal can make its fixed chrome overflow in short landscape viewports
      // even though the user cannot interact with it.
      resizeToAvoidBottomInset: false,
      backgroundColor: colors.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            PageHeader(
              key: TourTarget.guidingStatusBar.key,
              icon: SkotiqIcons.guider,
              title: 'Guiding',
              // Below the breakpoint the header keeps the title, the state
              // chip and the two actions; the connection sentence and the
              // button labels are the content that goes, not the type size.
              context: narrow ? null : _connectionLabel(isConnected),
              tabs: narrow && headerIsNarrow ? _buildNarrowTabs() : null,
              bottom:
                  narrow && !headerIsNarrow ? _buildTabStripRow(colors) : null,
              actions: _buildHeaderActions(isConnected, phd2State, narrow),
            ),
            if (settingsAsync.hasError)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  SkotiqTokens.space2xl,
                  SkotiqTokens.spaceMd,
                  SkotiqTokens.space2xl,
                  0,
                ),
                child: SkotiqBanner(
                  title: 'Guiding defaults unavailable.',
                  message: 'Settle and dither edits are disabled. '
                      '${settingsAsync.error}',
                  tone: BannerTone.error,
                  action: SkotiqButton(
                    label: 'Retry',
                    variant: ButtonVariant.secondary,
                    size: ButtonSize.small,
                    onPressed: () => ref.invalidate(appSettingsProvider),
                  ),
                ),
              ),
            Expanded(
              child: narrow
                  ? _buildMobileLayout(
                      colors, isConnected, phd2State, guideStats)
                  : _buildDesktopLayout(
                      colors, isConnected, phd2State, guideStats),
            ),
          ],
        ),
      ),
    );
  }

  /// The page header's actions: the guider state chip, the ONE connect action
  /// and the settings icon button (06 §Guiding).
  ///
  /// Below the shell breakpoint the connect action collapses to an icon
  /// button: at 360 px the labeled button, the chip and the title cannot
  /// share the row, and 07 says reduce content rather than shrink type.
  List<Widget> _buildHeaderActions(
    bool isConnected,
    Phd2State phd2State,
    bool narrow,
  ) {
    final guiderState = ref.watch(guiderStateProvider);
    final cameraLost = ref.watch(guiderLoopingCameraLostProvider);
    final guiderId = _selectedGuiderId();
    final isPhd2Guider = _selectedGuiderKind() == GuiderKind.phd2;
    final connecting =
        guiderState.connectionState == DeviceConnectionState.connecting;

    final (IconData icon, String label, VoidCallback? onPressed) =
        _connectAction(isConnected, isPhd2Guider, connecting, guiderId);

    return [
      // At 360 dp "Not guiding" beside the buttons cut the title to "Guidi…";
      // the star view already says nothing is guiding. Every live state
      // still shows.
      if (!(narrow && phd2State == Phd2State.stopped))
        SkotiqChip(
          label: context.l10n.text(
            guiderStateLabel(phd2State, cameraLost: cameraLost).$1,
          ),
          tone: guiderStateChipTone(phd2State, cameraLost: cameraLost),
          dot: true,
        ),
      if (narrow)
        SkotiqIconButton(
          key: TourTarget.guidingConnectButton.key,
          icon: icon,
          tooltip: label,
          onPressed: onPressed,
        )
      else
        SkotiqButton(
          key: TourTarget.guidingConnectButton.key,
          label: label,
          icon: icon,
          variant: ButtonVariant.secondary,
          size: PageHeader.actionButtonSize,
          // While a connect is in flight the guider sits in the `connecting`
          // state — a disabled, spinning affordance so a second tap cannot
          // launch/socket PHD2 again (connect is not abortable mid-flight).
          isLoading: connecting,
          onPressed: onPressed,
        ),
      SkotiqIconButton(
        icon: SkotiqIcons.settings,
        tooltip: isPhd2Guider ? 'PHD2 connection settings' : 'Guider settings',
        onPressed: () => switch (_selectedGuiderKind()) {
          GuiderKind.phd2 => _showConnectionDialog(),
          GuiderKind.builtin => _showBuiltinSettings(narrow),
          GuiderKind.demo ||
          GuiderKind.external =>
            context.go(AppRoute.equipment.path),
        },
      ),
    ];
  }

  /// The one connect-side action for the current guider state.
  (IconData, String, VoidCallback?) _connectAction(
    bool isConnected,
    bool isPhd2Guider,
    bool connecting,
    String? guiderId,
  ) {
    if (connecting) {
      return (SkotiqIcons.connected, 'Connecting\u2026', null);
    }
    if (!isConnected && isPhd2Guider) {
      return (
        SkotiqIcons.connected,
        'Connect',
        () => connectPhd2(ref, context: context),
      );
    }
    if (!isConnected && guiderId != null) {
      return (
        SkotiqIcons.connected,
        'Connect',
        () => _connectProfileGuider(guiderId),
      );
    }
    if (isConnected) {
      return (
        LucideIcons.plugZap,
        'Disconnect',
        () => isPhd2Guider
            ? disconnectPhd2(ref, context: context)
            : _disconnectActiveGuider(),
      );
    }
    return (
      SkotiqIcons.guider,
      'Equipment',
      () => context.go(AppRoute.equipment.path),
    );
  }
}
