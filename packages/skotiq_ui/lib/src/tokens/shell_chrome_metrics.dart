import 'package:flutter/widgets.dart';

import 'package:skotiq_design/skotiq_design.dart';

/// Layout metrics for app shell chrome (title bar, status bar, bottom nav).
///
/// Desktop uses a compact custom title bar ([titleBarHeight]) distinct from
/// in-screen [SkotiqTokens.appBarHeight] headers.
abstract final class ShellChromeMetrics {
  ShellChromeMetrics._();

  /// The top bar: brand, command field, global actions, window controls.
  static const double titleBarHeight = 44.0;

  /// The main area's top band: clock/LST at the left, global actions and the
  /// window controls at the right. It is the window's drag strip, so it is
  /// taller than a dense control row — the empty space is the affordance.
  static const double topBandHeight = 58.0;

  /// One window control: a 30x30 square, glyph centered.
  static const double windowButtonSize = 30.0;

  /// Corner radius on [windowButtonSize].
  static const double windowButtonRadius = 9.0;

  /// Glyph size inside a window control.
  static const double windowButtonIconSize = 16.0;

  /// Gap between adjacent window controls.
  static const double windowButtonGap = 2.0;

  /// Space between the last window control and the window's right edge.
  static const double topBandRightInset = 14.0;

  /// Height of the 1 px rule between the top band's action cluster and the
  /// window controls.
  static const double topBandSeparatorHeight = 18.0;

  /// The strip at the very top of the sidebar that drags the window.
  static const double sidebarDragStripHeight = 12.0;

  /// On macOS the traffic lights inset over the sidebar's top-left and the
  /// strip must leave them room.
  static const double sidebarDragStripHeightMacOS = 40.0;

  /// Invisible resize grip along each edge of an undecorated Linux window.
  static const double windowResizeEdgeSize = 5.0;

  /// Wider grip at the corners so diagonal resizes are easy to land.
  static const double windowResizeCornerSize = 14.0;

  /// Windows-style caption button width.
  static const double windowControlWidth = 46.0;

  /// Caption button height; matches [titleBarHeight].
  static const double windowControlHeight = titleBarHeight;

  /// The instrument bar — the app's ONE persistent status surface.
  static const double statusBarHeight = 32.0;

  /// The page header row every routed screen starts with.
  static const double pageHeaderHeight = 56.0;

  /// The page header below [SkotiqTokens.breakpointTablet], where the tabs move to
  /// their own scrollable second row.
  static const double pageHeaderHeightNarrow = 48.0;

  /// The 28px status strip that stands in for the instrument bar inside the
  /// Tonight and Imaging page headers below [SkotiqTokens.breakpointTablet].
  static const double narrowStatusStripHeight = 28.0;

  /// A right-hand side panel column.
  static const double sidePanelWidth = 320.0;

  /// The vertical icon strip that selects a side panel's sections.
  static const double sidePanelStripWidth = 44.0;

  /// The same strip when each button names its section under the glyph.
  static const double sidePanelLabeledStripWidth = 60.0;

  /// One rail destination: a 40x40 square when collapsed, 40 high when
  /// expanded.
  static const double railItemSize = 40.0;

  /// A rail destination's height when the window is too short for nine
  /// 40 px items, their group headings and the collapse toggle: the rail
  /// compacts to this before it resorts to scrolling.
  static const double railItemSizeCompact = 32.0;

  /// How long the pointer rests on a collapsed rail item before its label
  /// appears (04 §3.1).
  ///
  /// A hover DELAY, not a transition, which is why it is not on the motion
  /// scale (120 / 160 / 220): those say how long a change takes, this says how
  /// long to wait before deciding the pointer meant to stop there.
  static const Duration railTooltipDelay = Duration(milliseconds: 200);

  /// Rail width, icons only. The default.
  static const double railWidthCollapsed = SkotiqTokens.sidebarCollapsed;

  /// Rail width with labels.
  static const double railWidthExpanded = SkotiqTokens.sidebarExpanded;

  /// Preferred width for the remote-access share dialog content.
  static const double shareDialogPreferredWidth = 420.0;

  /// Instrument separator height inside the instrument bar.
  static const double statusBarDividerHeight = 14.0;

  /// Chrome below the main content [Stack].
  ///
  /// Below [SkotiqTokens.breakpointTablet] that is the bottom nav ALONE: the narrow
  /// shell has no instrument bar at all (04 §5).
  static double contentStackBottomChromeHeight({required bool useBottomNav}) {
    return useBottomNav ? BottomNavMetrics.barHeight : statusBarHeight;
  }

  /// Minimum bottom offset for floating overlays in the content stack
  /// (autofocus progress, polar alignment).
  ///
  /// The content stack already ends above the bottom nav (which takes the
  /// system inset) or the instrument bar, so neither is added again.
  /// Without a bottom nav the stack can reach the screen's foot, so the
  /// system inset is kept there.
  static double floatingOverlayBottomInset(
    BuildContext context, {
    required bool useBottomNav,
    double margin = 16.0,
  }) {
    return (useBottomNav ? 0.0 : MediaQuery.paddingOf(context).bottom) + margin;
  }
}

/// Bottom navigation strip metrics used by [SkotiqBottomNavigation].
abstract final class BottomNavMetrics {
  BottomNavMetrics._();

  static const double barHeight = 64.0;

  /// The rail that replaces the bar on a phone held on its side: wide enough
  /// for a slot's pill and its label.
  static const double railWidth = 76.0;

  /// The selected-state pill behind a slot's icon: 48 x 28, fully rounded.
  static const double itemPillWidth = 48.0;
  static const double itemPillHeight = 28.0;

  static const Duration itemSelectionAnimationDuration = Duration(
    milliseconds: 180,
  );

  static const double itemBorderRadius = SkotiqTokens.radiusFull;
  static const double itemIconSize = SkotiqTokens.iconMd;
  static const double itemIconLabelGap = SkotiqTokens.spaceXs;
}
