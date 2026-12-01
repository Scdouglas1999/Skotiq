import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_planetarium/skotiq_planetarium.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'catalog_tab.dart';
import 'info_tab.dart';
import 'lists_tab.dart';
import 'pill_tab.dart';
import 'search_tab.dart';
import 'tonight_tab.dart';

// Re-export all tab widgets and shared widgets so existing imports still work
export 'tonight_tab.dart';
export 'catalog_tab.dart' show CatalogTab;
export 'search_tab.dart';
export 'info_tab.dart';
export 'lists_tab.dart';
export 'sidebar_shared_widgets.dart';

/// The plan panel's tabs, in the order the pills and the bodies show them.
enum PlanPanelTab {
  tonight(SkotiqIcons.moon, 'Tonight'),
  catalog(SkotiqIcons.book, 'Catalog'),
  lists(SkotiqIcons.list, 'Lists'),
  search(SkotiqIcons.search, 'Search'),
  info(SkotiqIcons.info, 'Info');

  const PlanPanelTab(this.icon, this.label);

  final IconData icon;
  final String label;

  Widget body(SkotiqColors colors) => switch (this) {
        PlanPanelTab.tonight => TonightTab(colors: colors),
        PlanPanelTab.catalog => CatalogTab(colors: colors),
        PlanPanelTab.lists => ListsTab(colors: colors),
        PlanPanelTab.search => SearchResultsTab(colors: colors),
        // Watches the selection so picking an object in another tab fills
        // Info without closing the panel.
        PlanPanelTab.info => Consumer(
            builder: (context, ref, _) => InfoTab(
              colors: colors,
              selectedObject: ref.watch(selectedObjectProvider),
            ),
          ),
      };
}

/// The planetarium sidebar sub-tabs, rendered as filled icon-over-label pills
/// matching the imaging panel's sub-tabs.
///
/// This drives the ambient [DefaultTabController] (one tab per
/// [PlanPanelTab]) so taps, swipes on
/// the [TabBarView], and programmatic index changes all stay in sync. The pill
/// styling is shared with the imaging panel via [PillTab].
class SidebarTabs extends StatelessWidget {
  final SkotiqColors colors;

  const SidebarTabs({super.key, required this.colors});

  @override
  Widget build(BuildContext context) {
    final controller = DefaultTabController.of(context);
    // On phone (esp. the short cover-screen sheet) use the dense pill + tighter
    // padding/gaps so the 5-tab row claims far less of the scarce height.
    final dense = Responsive.isPhone(context);
    final gap = dense ? 4.0 : 6.0;

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceAlt,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      padding: EdgeInsets.all(dense ? 4 : 6),
      child: AnimatedBuilder(
        animation: controller.animation!,
        builder: (context, _) {
          final selected = controller.index;
          return Row(
            children: [
              for (final tab in PlanPanelTab.values) ...[
                if (tab.index > 0) SizedBox(width: gap),
                Expanded(
                  child: PillTab(
                    icon: tab.icon,
                    label: tab.label,
                    isSelected: selected == tab.index,
                    onTap: () => controller.animateTo(tab.index),
                    colors: colors,
                    dense: dense,
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
