// ignore_for_file: invalid_use_of_protected_member
// Context-menu, plan-panel and phone search sheet presenters.
part of '../planetarium_screen.dart';

extension _PlanetariumScreenSheets on _PlanetariumScreenState {
  void _showContextMenu(BuildContext context, Offset position) {
    showSkotiqMenuAt<String>(context, position, const [
      SkotiqMenuChoice('reset', 'Reset view', icon: SkotiqIcons.home),
      SkotiqMenuChoice('grid', 'Toggle grid', icon: SkotiqIcons.grid),
      SkotiqMenuChoice(
        'constellations',
        'Toggle constellations',
        icon: SkotiqIcons.activity,
      ),
      SkotiqMenuChoice('fov', 'Toggle FOV overlay', icon: SkotiqIcons.frame),
    ]).then((picked) {
      if (picked == null) return;
      switch (picked.$1) {
        case 'reset':
          _resetView();
          break;
        case 'grid':
          ref.read(skyRenderConfigProvider.notifier).toggleGrid();
          break;
        case 'constellations':
          ref.read(skyRenderConfigProvider.notifier).toggleConstellationLines();
          break;
        case 'fov':
          _update(() => _showFOV = !_showFOV);
          break;
      }
    });
  }

  /// Surfaces the desktop side-column (SidebarTabs → Tonight / Catalog / Lists
  /// / Search / Info) on phones as a draggable bottom sheet. The mobile layout
  /// has no room for the always-visible side panel, so it lives behind a FAB.
  ///
  /// The tab bodies rely on a bounded height (they contain
  /// `Expanded`/`ListView`), which the draggable sheet's sized child provides.
  /// It opens at its full height: the panel's header and tabs need the room on
  /// a short landscape window as much as on a portrait phone.
  void _showSidebarPanelSheet(BuildContext context, SkotiqColors colors) {
    showSkotiqSheet<void>(
      context: context,
      extent: const SkotiqSheetExtent(
        initial: SkotiqTokens.sheetMaxHeightFraction,
      ),
      scrollableBuilder: (sheetContext, scrollController) => _planPanel(colors),
    );
  }

  void _showMobileSearchDialog(BuildContext context, SkotiqColors colors) {
    showSkotiqSheet<void>(
      context: context,
      scrollableBuilder: (sheetContext, scrollController) => MobileSearchSheet(
        colors: colors,
        scrollController: scrollController,
        onObjectSelected: (obj) {
          ref.read(selectedObjectProvider.notifier).selectObject(obj);
          ref.read(skyViewStateProvider.notifier).lookAt(obj.coordinates);
          Navigator.of(sheetContext).pop();
        },
        onCoordinatesChosen: () => Navigator.of(sheetContext).pop(),
      ),
    );
  }
}
