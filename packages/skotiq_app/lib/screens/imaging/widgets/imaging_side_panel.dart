import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'filter_wheel_selector.dart';
import '../../../tours/tour_target.dart';
import '../tabs/mount_tab.dart';
import 'annotation_panel.dart';
import 'calibration_section.dart';
import 'camera_panel.dart';
import 'capture_panel.dart';
import 'depthlock/depthlock_panel.dart';
import 'focus_panel.dart';
import 'guiding_panel.dart';
import 'rotator_panel.dart';

/// The sections of the Imaging screen's right column, in strip order.
enum ImagingSection {
  capture,
  camera,
  focus,
  guiding,
  mount,
  filterWheel,
  rotator,
  annotations,
  depthLock;

  /// The strip button. Tooltips are sentence case (06 "Copy rules").
  SidePanelSection get strip => switch (this) {
        capture => const SidePanelSection(
            icon: SkotiqIcons.camera, tooltip: 'Capture', label: 'Capture'),
        camera => const SidePanelSection(
            icon: SkotiqIcons.temperature, tooltip: 'Camera', label: 'Camera'),
        focus => SidePanelSection(
            icon: SkotiqIcons.focuser,
            tooltip: 'Focus',
            label: 'Focus',
            buttonKey: TourTarget.imagingFocusTab.key,
          ),
        guiding => const SidePanelSection(
            icon: SkotiqIcons.guider, tooltip: 'Guiding', label: 'Guiding'),
        mount => SidePanelSection(
            icon: SkotiqIcons.mount,
            tooltip: 'Mount',
            label: 'Mount',
            buttonKey: TourTarget.imagingMountTab.key,
          ),
        filterWheel => const SidePanelSection(
            icon: SkotiqIcons.filterWheel,
            tooltip: 'Filter wheel',
            label: 'Filters',
          ),
        rotator => const SidePanelSection(
            icon: SkotiqIcons.rotator, tooltip: 'Rotator', label: 'Rotator'),
        annotations => const SidePanelSection(
            icon: SkotiqIcons.tag,
            tooltip: 'Annotations',
            label: 'Annotate',
          ),
        // The name alone says nothing about what DepthLock is, so the
        // tooltip introduces it.
        depthLock => const SidePanelSection(
            icon: SkotiqIcons.target,
            tooltip: 'DepthLock: goals for faint detail',
            label: 'DepthLock',
          ),
      };
}

/// The selected Imaging section; kept so the choice survives navigating away
/// and back.
final selectedImagingSectionProvider =
    StateProvider<ImagingSection>((ref) => ImagingSection.capture);

/// The Imaging screen's right column (06 §Imaging, 05 §15): the
/// [ImagingSection]s on a [SidePanel]'s icon strip.
class ImagingSidePanel extends ConsumerWidget {
  const ImagingSidePanel({
    super.key,
    required this.colors,
    required this.selectedSection,
    required this.onSectionSelected,
    this.collapsed = false,
  });

  final SkotiqColors colors;

  final ImagingSection selectedSection;

  final ValueChanged<ImagingSection> onSectionSelected;

  /// Animated shut by the page header's `panel-right` button.
  final bool collapsed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SidePanel(
      sections: [for (final section in ImagingSection.values) section.strip],
      selectedSection: selectedSection.index,
      onSectionSelected: (i) => onSectionSelected(ImagingSection.values[i]),
      collapsed: collapsed,
      child: ImagingSectionBody(colors: colors, section: selectedSection),
    );
  }
}

/// The body of one strip section. Shared with the narrow bottom sheet, which
/// picks its section from a horizontal chip strip instead of the icon rail.
class ImagingSectionBody extends StatelessWidget {
  const ImagingSectionBody({
    super.key,
    required this.colors,
    required this.section,
  });

  final SkotiqColors colors;
  final ImagingSection section;

  Widget _body(ImagingSection section) => switch (section) {
        ImagingSection.capture => CapturePanel(colors: colors),
        ImagingSection.camera => _CameraSection(colors: colors),
        ImagingSection.focus => FocusPanel(colors: colors),
        ImagingSection.guiding => GuidingPanel(colors: colors),
        ImagingSection.mount => const MountTab(),
        ImagingSection.filterWheel => _FilterWheelSection(colors: colors),
        ImagingSection.rotator => RotatorPanel(colors: colors),
        ImagingSection.annotations => AnnotationTabPanel(colors: colors),
        ImagingSection.depthLock => DepthLockPanel(colors: colors),
      };

  @override
  Widget build(BuildContext context) {
    // IndexedStack keeps every section's own state (a half-typed field, a
    // guiding graph's history) alive while another one is on screen.
    // Hidden sections run no tickers, and the ones that follow telemetry
    // stop following it (see `watchWhileShown`).
    return IndexedStack(
      index: section.index,
      children: <Widget>[
        for (final each in ImagingSection.values)
          TickerMode(enabled: each == section, child: _body(each)),
      ],
    );
  }
}

/// Cooling controls and the calibration builder share ONE scroll view so the
/// cooling rows keep their natural height.
class _CameraSection extends StatelessWidget {
  const _CameraSection({required this.colors});

  final SkotiqColors colors;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          CameraPanel(colors: colors, scrollable: false),
          const SizedBox(height: SkotiqTokens.spaceLg),
          CalibrationSection(colors: colors),
        ],
      ),
    );
  }
}

/// The filter wheel's positions. The capture bar carries the same selection as
/// a one-line dropdown; this section is where the whole wheel is visible.
class _FilterWheelSection extends ConsumerWidget {
  const _FilterWheelSection({required this.colors});

  final SkotiqColors colors;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filterState = ref.watch(filterWheelStateProvider);
    final connected =
        filterState.connectionState == DeviceConnectionState.connected;

    if (!connected || filterState.filterNames.isEmpty) {
      return const EmptyState.compact(
        icon: SkotiqIcons.filterWheel,
        title: 'No filter wheel',
        body: 'Connect a filter wheel to choose a filter for each frame.',
      );
    }

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const SectionTitle(
            icon: SkotiqIcons.filterWheel,
            title: 'Filter wheel',
          ),
          FilterWheelSelector(
            style: FilterSelectorStyle.buttons,
            // The wheel is the screen's only filter-position control, so the
            // exposure settings mirror has to follow the selection or every
            // reader of `exposureSettings.filter` contradicts the header the
            // next frame is written with.
            onFilterSelected: (int position, String name) {
              final settings = ref.read(exposureSettingsProvider);
              ref
                  .read(manualExposureSettingsUpdaterProvider)
                  .update(settings.copyWith(filter: name));
            },
          ),
        ],
      ),
    );
  }
}
