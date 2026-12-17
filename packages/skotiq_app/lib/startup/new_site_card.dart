import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart' show FilesStorageRows, LocationRows;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../router/app_routes.dart';
import '../router/settings_sections.dart';
import '../utils/snackbar_helper.dart';
import '../utils/startup_surface_queue.dart';
import 'app_ui_context.dart';

/// Puts up the "New site?" card when [newSitePromptProvider] has a question.
class NewSiteListener extends ConsumerStatefulWidget {
  const NewSiteListener({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<NewSiteListener> createState() => _NewSiteListenerState();
}

class _NewSiteListenerState extends ConsumerState<NewSiteListener> {
  static const _maxNavigatorWaits = 30;

  bool _showing = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual<NewSiteCandidate?>(newSitePromptProvider, (_, next) {
      if (next != null) _show(next);
    }, fireImmediately: true);
  }

  void _show(NewSiteCandidate candidate, {int waits = 0}) {
    if (_showing || !mounted) return;
    final uiContext = appUiContext(ref.read, context);
    if (uiContext == null || !uiContext.mounted) {
      // The router has not built its Navigator yet; try again next frame.
      if (waits >= _maxNavigatorWaits) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final pending = ref.read(newSitePromptProvider);
        if (pending != null) _show(pending, waits: waits + 1);
      });
      return;
    }
    _showing = true;
    unawaited(
      ref.read(startupSurfaceQueueProvider).run(() async {
        try {
          if (!uiContext.mounted) return;
          // Read before the dialog: this widget may be gone when it closes.
          final prompt = ref.read(newSitePromptProvider.notifier);
          final choices = await showDialog<NewSiteChoices>(
            context: uiContext,
            barrierDismissible: false,
            builder: (_) => NewSiteCard(candidate: candidate),
          );
          if (choices == null) {
            await prompt.dismiss(candidate);
            return;
          }
          await prompt.answer(candidate, choices);
          if (uiContext.mounted) _openPages(uiContext, choices);
        } finally {
          _showing = false;
          if (mounted) {
            final pending = ref.read(newSitePromptProvider);
            if (pending != null && !identical(pending, candidate)) {
              _show(pending);
            }
          }
        }
      }),
    );
  }

  /// One page opens; the other is offered beside it when both were chosen.
  void _openPages(BuildContext context, NewSiteChoices choices) {
    void openOutputFolder() => openSettingsRow(
          context,
          SettingsSectionId.filesStorage,
          FilesStorageRows.filePaths.title,
        );
    if (choices.reviewHorizon) {
      openSettingsRow(
        context,
        SettingsSectionId.location,
        LocationRows.localHorizonMask.title,
      );
      if (choices.changeOutputFolder) {
        context.showInfoSnackBar(
          'The output folder is in Settings, Files and storage.',
          action: SnackBarAction(label: 'Open', onPressed: openOutputFolder),
        );
      }
    } else if (choices.changeOutputFolder) {
      openOutputFolder();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Asks whether the rig is at a new site, and what to do about it. Nothing
/// here holds a run: it is a question, answered once per place.
class NewSiteCard extends StatefulWidget {
  const NewSiteCard({super.key, required this.candidate});

  final NewSiteCandidate candidate;

  @override
  State<NewSiteCard> createState() => _NewSiteCardState();
}

class _NewSiteCardState extends State<NewSiteCard> {
  late bool _updateSite = !widget.candidate.storedIsCandidate;
  bool _markStale = true;
  bool _reviewHorizon = true;
  bool _changeOutputFolder = false;

  NewSiteCandidate get _c => widget.candidate;

  static String _place(double latitude, double longitude) {
    final ns = latitude < 0 ? 'S' : 'N';
    final ew = longitude < 0 ? 'W' : 'E';
    return '${latitude.abs().toStringAsFixed(4)}° $ns, '
        '${longitude.abs().toStringAsFixed(4)}° $ew';
  }

  String get _lead {
    final km = _c.distanceKm.round();
    final place = _place(_c.latitude, _c.longitude);
    return _c.storedIsCandidate
        ? 'The site on this computer moved $km km, to $place.'
        : '${_c.source.label[0].toUpperCase()}'
            '${_c.source.label.substring(1)} puts the rig at $place, '
            '$km km from the stored site.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final elevation = _c.elevation;
    return SkotiqDialog(
      title: 'New site?',
      icon: SkotiqIcons.globe,
      width: 520,
      showCloseButton: false,
      actions: [
        SkotiqButton(
          key: const ValueKey('newSite.dismiss'),
          label: 'Not a new site',
          variant: ButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        SkotiqButton(
          key: const ValueKey('newSite.apply'),
          label: 'Apply',
          variant: ButtonVariant.primary,
          onPressed: () => Navigator.of(context).pop(
            NewSiteChoices(
              updateSite: _updateSite,
              reviewHorizon: _reviewHorizon,
              changeOutputFolder: _changeOutputFolder,
              markAlignmentStale: _markStale,
            ),
          ),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_lead, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 4),
          Text(
            'The horizon, the output folder, polar alignment and guide '
            'calibration may all belong to the old site.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          if (!_c.storedIsCandidate)
            _Choice(
              key: const ValueKey('newSite.updateSite'),
              label: elevation == null
                  ? 'Update the stored site to this location'
                  : 'Update the stored site to this location and '
                      '${elevation.round()} m',
              value: _updateSite,
              onChanged: (v) => setState(() => _updateSite = v),
            ),
          _Choice(
            key: const ValueKey('newSite.markStale'),
            label: 'Mark polar alignment and guide calibration as stale',
            value: _markStale,
            onChanged: (v) => setState(() => _markStale = v),
          ),
          _Choice(
            key: const ValueKey('newSite.reviewHorizon'),
            label: 'Review the horizon',
            value: _reviewHorizon,
            onChanged: (v) => setState(() => _reviewHorizon = v),
          ),
          _Choice(
            key: const ValueKey('newSite.outputFolder'),
            label: 'Change the output folder',
            value: _changeOutputFolder,
            onChanged: (v) => setState(() => _changeOutputFolder = v),
          ),
        ],
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              SkotiqCheckbox(
                  value: value, onChanged: (v) => onChanged(v ?? false)),
              const SizedBox(width: 8),
              Expanded(
                child:
                    Text(label, style: Theme.of(context).textTheme.bodyMedium),
              ),
            ],
          ),
        ),
      );
}
