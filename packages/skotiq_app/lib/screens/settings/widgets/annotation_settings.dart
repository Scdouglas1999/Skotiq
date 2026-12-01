import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/settings.dart' show AnnotationsRows;

import 'settings_widgets.dart';
import '../../../utils/snackbar_helper.dart';

class AnnotationSettingsPage extends ConsumerWidget {
  const AnnotationSettingsPage({super.key});

  SettingsPage _authorityState({
    required BuildContext context,
    required String authority,
    required VoidCallback onRetry,
    Object? error,
  }) {
    return SettingsPage(
      title: AnnotationsRows.annotations.title,
      description: 'Configure object annotations on captured images',
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Column(
            children: [
              if (error == null)
                const SkotiqMark(motion: SkotiqMarkMotion.loading, size: 36)
              else
                Icon(
                  LucideIcons.alertTriangle,
                  color: SkotiqColors.of(context).error,
                ),
              const SizedBox(height: 12),
              Text(
                error == null
                    ? 'Loading $authority…'
                    : 'Could not load $authority',
                textAlign: TextAlign.center,
              ),
              if (error != null) ...[
                const SizedBox(height: 6),
                Text(
                  userFacingError(error),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                SkotiqButton(
                  label: 'Retry annotation settings',
                  icon: LucideIcons.refreshCw,
                  variant: ButtonVariant.secondary,
                  size: ButtonSize.small,
                  onPressed: onRetry,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _resetAuthority(
    BuildContext context, {
    required String label,
    required Future<void> Function() reset,
  }) async {
    try {
      await reset();
      if (context.mounted) {
        context.showInfoSnackBar('$label reset to defaults');
      }
    } catch (error) {
      if (context.mounted) {
        context.showErrorSnackBar(
          'Could not reset $label: ${userFacingError(error)}',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settingsAsync = ref.watch(annotationSettingsProvider);
    final markerStyleAsync = ref.watch(annotationMarkerStyleProvider);

    if (settingsAsync.hasError) {
      return _authorityState(
        context: context,
        authority: 'annotation display settings',
        error: settingsAsync.error,
        onRetry: () => ref.invalidate(annotationSettingsProvider),
      );
    }
    if (!settingsAsync.hasValue) {
      return _authorityState(
        context: context,
        authority: 'annotation display settings',
        onRetry: () => ref.invalidate(annotationSettingsProvider),
      );
    }
    if (markerStyleAsync.hasError) {
      return _authorityState(
        context: context,
        authority: 'annotation marker styles',
        error: markerStyleAsync.error,
        onRetry: () => ref.invalidate(annotationMarkerStyleProvider),
      );
    }
    if (!markerStyleAsync.hasValue) {
      return _authorityState(
        context: context,
        authority: 'annotation marker styles',
        onRetry: () => ref.invalidate(annotationMarkerStyleProvider),
      );
    }

    final settingsNotifier = ref.read(annotationSettingsProvider.notifier);
    final markerNotifier = ref.read(annotationMarkerStyleProvider.notifier);

    final settings = settingsAsync.requireValue;
    final markerStyle = markerStyleAsync.requireValue;

    return SettingsPage(
      title: AnnotationsRows.annotations.title,
      description: 'Configure object annotations on captured images',
      children: [
        // Display Settings
        SettingsSection(
          title: AnnotationsRows.display.title,
          children: [
            SettingRow(
              title: AnnotationsRows.enableAnnotations.title,
              subtitle: AnnotationsRows.enableAnnotations.subtitle,
              trailing: SettingsSwitch(
                value: settings.enabled,
                onChanged: (value) => settingsNotifier.setEnabled(value),
              ),
            ),
            SettingRow(
              title: AnnotationsRows.showLabels.title,
              subtitle: AnnotationsRows.showLabels.subtitle,
              trailing: SettingsSwitch(
                value: settings.showLabels,
                onChanged: (value) => settingsNotifier.setShowLabels(value),
              ),
            ),
            SettingRow(
              title: AnnotationsRows.showMagnitudes.title,
              subtitle: AnnotationsRows.showMagnitudes.subtitle,
              trailing: SettingsSwitch(
                value: settings.showMagnitudes,
                onChanged: (value) => settingsNotifier.setShowMagnitudes(value),
              ),
            ),
            SettingRow(
              title: AnnotationsRows.maxObjectsDisplay.title,
              subtitle: AnnotationsRows.maxObjectsDisplay.subtitle,
              trailing: SettingsCompactSlider(
                value: settings.maxObjectsToDisplay.toDouble(),
                min: 50,
                max: 2000,
                divisions: 39,
                format: (value) => value.toInt().toString(),
                onChanged: (value) =>
                    settingsNotifier.setMaxObjectsToDisplay(value.toInt()),
              ),
              stackWhenNarrow: true,
            ),
            SettingRow(
              title: AnnotationsRows.gridOverlay.title,
              subtitle: AnnotationsRows.gridOverlay.subtitle,
              trailing: SettingsChoice<GridType>(
                value: settings.gridType,
                values: const [
                  GridType.none,
                  GridType.pixel,
                  GridType.celestial,
                ],
                labelOf: (type) => switch (type) {
                  GridType.none => 'Off',
                  GridType.pixel => 'Pixel',
                  GridType.celestial => 'RA/Dec',
                },
                onChanged: settingsNotifier.setGridType,
              ),
            ),
          ],
        ),
        const SettingsGap(),

        // Magnitude Filtering
        SettingsSection(
          title: AnnotationsRows.magnitudeFilter.title,
          children: [
            SettingRow(
              title: AnnotationsRows.minimumMagnitude.title,
              subtitle: AnnotationsRows.minimumMagnitude.subtitle,
              trailing: SettingsCompactSlider(
                value: settings.minMagnitude,
                min: -5,
                max: 10,
                divisions: 30,
                format: (value) => value.toStringAsFixed(1),
                onChanged: (value) => settingsNotifier.setMinMagnitude(value),
              ),
              stackWhenNarrow: true,
            ),
            SettingRow(
              title: AnnotationsRows.maximumMagnitude.title,
              subtitle: AnnotationsRows.maximumMagnitude.subtitle,
              trailing: SettingsCompactSlider(
                value: settings.magnitudeCutoff,
                min: 8,
                max: 22,
                divisions: 28,
                format: (value) => value.toStringAsFixed(1),
                onChanged: (value) =>
                    settingsNotifier.setMagnitudeCutoff(value),
              ),
              stackWhenNarrow: true,
            ),
          ],
        ),
        const SettingsGap(),

        // Object Types
        SettingsSection(
          title: AnnotationsRows.objectTypes.title,
          children: [
            ObjectTypeToggle(
              title: AnnotationsRows.galaxies.title,
              isEnabled: settings.visibleTypes
                  .contains(AnnotationObjectFilter.galaxies),
              onChanged: (value) => settingsNotifier
                  .toggleObjectType(AnnotationObjectFilter.galaxies),
            ),
            ObjectTypeToggle(
              title: AnnotationsRows.nebulae.title,
              isEnabled: settings.visibleTypes
                  .contains(AnnotationObjectFilter.nebulae),
              onChanged: (value) => settingsNotifier
                  .toggleObjectType(AnnotationObjectFilter.nebulae),
            ),
            ObjectTypeToggle(
              title: AnnotationsRows.starClusters.title,
              isEnabled: settings.visibleTypes
                  .contains(AnnotationObjectFilter.starClusters),
              onChanged: (value) => settingsNotifier
                  .toggleObjectType(AnnotationObjectFilter.starClusters),
            ),
            ObjectTypeToggle(
              title: AnnotationsRows.planetaryNebulae.title,
              isEnabled: settings.visibleTypes
                  .contains(AnnotationObjectFilter.planetaryNebulae),
              onChanged: (value) => settingsNotifier
                  .toggleObjectType(AnnotationObjectFilter.planetaryNebulae),
            ),
            ObjectTypeToggle(
              title: AnnotationsRows.stars.title,
              isEnabled:
                  settings.visibleTypes.contains(AnnotationObjectFilter.stars),
              onChanged: (value) => settingsNotifier
                  .toggleObjectType(AnnotationObjectFilter.stars),
            ),
            ObjectTypeToggle(
              title: AnnotationsRows.otherObjects.title,
              isEnabled:
                  settings.visibleTypes.contains(AnnotationObjectFilter.other),
              onChanged: (value) => settingsNotifier
                  .toggleObjectType(AnnotationObjectFilter.other),
            ),
          ],
        ),
        const SettingsGap(),

        // Fade Effects
        SettingsSection(
          title: AnnotationsRows.fadeEffects.title,
          children: [
            SettingRow(
              title: AnnotationsRows.fadeWhenNotHovering.title,
              subtitle: AnnotationsRows.fadeWhenNotHovering.subtitle,
              trailing: SettingsSwitch(
                value: settings.fadeWhenNotHovering,
                onChanged: (value) =>
                    settingsNotifier.setFadeWhenNotHovering(value),
              ),
            ),
            SettingRow(
              title: AnnotationsRows.hoverOpacity.title,
              subtitle: AnnotationsRows.hoverOpacity.subtitle,
              trailing: SettingsCompactSlider(
                value: settings.hoverOpacity,
                min: 0.3,
                max: 1.0,
                divisions: 14,
                format: (value) => '${(value * 100).toInt()}%',
                onChanged: (value) => settingsNotifier.setHoverOpacity(value),
              ),
              stackWhenNarrow: true,
            ),
            SettingRow(
              title: AnnotationsRows.idleOpacity.title,
              subtitle: AnnotationsRows.idleOpacity.subtitle,
              trailing: SettingsCompactSlider(
                value: settings.idleOpacity,
                min: 0.0,
                max: 0.5,
                divisions: 10,
                format: (value) => '${(value * 100).toInt()}%',
                onChanged: (value) => settingsNotifier.setIdleOpacity(value),
              ),
              stackWhenNarrow: true,
            ),
            SettingRow(
              title: AnnotationsRows.fadeDuration.title,
              subtitle: AnnotationsRows.fadeDuration.subtitle,
              trailing: SettingsCompactSlider(
                value: settings.fadeAnimationMs.toDouble(),
                min: 100,
                max: 1000,
                divisions: 9,
                format: (value) => '${value.toInt()}ms',
                onChanged: (value) =>
                    settingsNotifier.setFadeAnimationMs(value.toInt()),
              ),
              stackWhenNarrow: true,
            ),
          ],
        ),
        const SettingsGap(),

        // Click to Identify
        SettingsSection(
          title: AnnotationsRows.clickIdentify.title,
          children: [
            SettingRow(
              title: AnnotationsRows.enableClickIdentify.title,
              subtitle: AnnotationsRows.enableClickIdentify.subtitle,
              trailing: SettingsSwitch(
                value: settings.clickToIdentify,
                onChanged: (value) =>
                    settingsNotifier.setClickToIdentify(value),
              ),
            ),
            SettingRow(
              title: AnnotationsRows.searchRadius.title,
              subtitle: AnnotationsRows.searchRadius.subtitle,
              trailing: SettingsCompactSlider(
                value: settings.clickSearchRadiusArcsec,
                min: 5,
                max: 120,
                divisions: 23,
                format: (value) => '${value.toInt()}"',
                onChanged: (value) =>
                    settingsNotifier.setClickSearchRadius(value),
              ),
              stackWhenNarrow: true,
            ),
          ],
        ),
        const SettingsGap(),

        // Marker Styles
        SettingsSection(
          title: AnnotationsRows.markerStyles.title,
          children: [
            SettingRow(
              title: AnnotationsRows.strokeWidth.title,
              subtitle: AnnotationsRows.strokeWidth.subtitle,
              trailing: SettingsCompactSlider(
                value: markerStyle.strokeWidth,
                min: 0.5,
                max: 4.0,
                divisions: 7,
                format: (value) => value.toStringAsFixed(1),
                onChanged: (value) => markerNotifier.setStrokeWidth(value),
              ),
              stackWhenNarrow: true,
            ),
            SettingRow(
              title: AnnotationsRows.labelFontSize.title,
              subtitle: AnnotationsRows.labelFontSize.subtitle,
              trailing: SettingsCompactSlider(
                value: markerStyle.labelFontSize,
                min: 8,
                max: 18,
                divisions: 10,
                format: (value) => '${value.toInt()}px',
                onChanged: (value) => markerNotifier.setLabelFontSize(value),
              ),
              stackWhenNarrow: true,
            ),
            SettingRow(
              title: AnnotationsRows.scaleObjectSize.title,
              subtitle: AnnotationsRows.scaleObjectSize.subtitle,
              trailing: SettingsSwitch(
                value: markerStyle.scaleBySize,
                onChanged: (value) => markerNotifier.setScaleBySize(value),
              ),
            ),
          ],
        ),
        const SettingsGap(),

        // Automation
        SettingsSection(
          title: AnnotationsRows.automation.title,
          children: [
            SettingRow(
              title: AnnotationsRows.autoAnnotateImages.title,
              subtitle: AnnotationsRows.autoAnnotateImages.subtitle,
              trailing: SettingsSwitch(
                value: settings.autoAnnotate,
                onChanged: (value) => settingsNotifier.setAutoAnnotate(value),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),

        // Each persisted authority resets independently so a failed marker
        // write cannot masquerade as a successful all-settings reset.
        Center(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              SkotiqButton(
                label: 'Reset display settings',
                icon: LucideIcons.rotateCcw,
                variant: ButtonVariant.ghost,
                size: ButtonSize.small,
                onPressed: () {
                  _resetAuthority(
                    context,
                    label: 'Annotation display settings',
                    reset: settingsNotifier.reset,
                  );
                },
              ),
              SkotiqButton(
                label: 'Reset marker styles',
                icon: LucideIcons.rotateCcw,
                variant: ButtonVariant.ghost,
                size: ButtonSize.small,
                onPressed: () {
                  _resetAuthority(
                    context,
                    label: 'Annotation marker styles',
                    reset: markerNotifier.reset,
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}
