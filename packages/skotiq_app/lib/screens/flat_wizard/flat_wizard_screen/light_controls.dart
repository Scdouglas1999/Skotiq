part of '../flat_wizard_screen.dart';

/// Exposures the panel exposure picker offers, in seconds.
const List<double> _panelExposures = [0.1, 0.2, 0.5, 1, 2, 3, 5, 10];

/// What lights quick and batch flats, and, for a flat panel, the exposure it
/// holds, what happens to the cover afterwards and what the panel is doing.
class _LightPanel extends ConsumerWidget {
  const _LightPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(flatWizardProvider.notifier);
    final settings =
        ref.watch(flatWizardProvider.select((s) => s.globalSettings));
    final source = ref.watch(flatLightSourceProvider);
    final available = ref.watch(flatPanelAvailableProvider);
    final usePanel = source == FlatLightSource.panel;
    // A run reads these when it starts.
    final capturing =
        ref.watch(flatWizardProvider.select((s) => s.isCapturing));

    return FlatWizardPanel(
      title: 'Light',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          FormRow(
            label: 'Light source',
            labelWidth: _formLabelWidth,
            help: usePanel
                ? 'The wizard closes the cover, lights the panel and tunes '
                    'its brightness.'
                : 'A light you have already turned on. The wizard does not '
                    'touch the panel.',
            child: Semantics(
              label: 'Light source',
              child: SkotiqDropdown(
                key: const ValueKey('flat-light-source'),
                dense: true,
                isExpanded: true,
                value: source.name,
                items: [for (final s in FlatLightSource.values) s.name],
                itemLabels: [
                  for (final s in FlatLightSource.values) _lightSourceLabel(s),
                ],
                onChanged: capturing
                    ? null
                    : (picked) {
                        final chosen =
                            FlatLightSource.values.asNameMap()[picked];
                        if (chosen != null) notifier.setLightSource(chosen);
                      },
              ),
            ),
          ),
          if (usePanel && !available) ...[
            const SizedBox(height: SkotiqTokens.spaceMd),
            const SkotiqBanner(
              tone: BannerTone.warning,
              title: 'No flat panel is connected',
              message: 'Connect it in Equipment, or choose "Light already on".',
            ),
          ],
          if (usePanel) ...[
            const SizedBox(height: FormRow.rowGap),
            FormRow(
              label: 'Panel exposure',
              labelWidth: _formLabelWidth,
              help: 'Held for every filter while the brightness is tuned. '
                  'It changes only when the panel cannot reach the target.',
              child: _PanelExposurePicker(
                value: settings.panelExposure,
                min: settings.minExposure,
                max: settings.maxExposure,
                onChanged: capturing ? null : notifier.setPanelExposure,
              ),
            ),
            const SizedBox(height: FormRow.rowGap),
            FormRow(
              label: 'After flats',
              labelWidth: _formLabelWidth,
              help: settings.leaveCoverClosed
                  ? 'The cover stays closed and the light goes off.'
                  : 'The light goes off and the cover opens again if the '
                      'wizard closed it.',
              child: Semantics(
                label: 'After flats',
                child: SkotiqDropdown(
                  key: const ValueKey('flat-after-flats'),
                  dense: true,
                  isExpanded: true,
                  value: settings.leaveCoverClosed ? 'closed' : 'open',
                  items: const ['open', 'closed'],
                  itemLabels: const ['Open the cover', 'Leave it closed'],
                  onChanged: capturing
                      ? null
                      : (picked) =>
                          notifier.setLeaveCoverClosed(picked == 'closed'),
                ),
              ),
            ),
            const SizedBox(height: SkotiqTokens.spaceMd),
            const _PanelStatus(),
          ],
        ],
      ),
    );
  }
}

class _PanelExposurePicker extends StatelessWidget {
  const _PanelExposurePicker({
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final double value;
  final double min;
  final double max;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    final choices = {
      for (final e in _panelExposures)
        if (e >= min && e <= max) e,
      value,
    }.toList()
      ..sort();
    return SkotiqDropdown(
      key: const ValueKey('flat-panel-exposure'),
      dense: true,
      isExpanded: true,
      value: '$value',
      items: [for (final e in choices) '$e'],
      itemLabels: [for (final e in choices) QuantityFormat.exposure(e)],
      onChanged: switch (onChanged) {
        final change? => (picked) {
            if (picked == null) return;
            final seconds = double.tryParse(picked);
            if (seconds != null) change(seconds);
          },
        null => null,
      },
    );
  }
}

/// The panel as a run reads it while it captures, otherwise as the device
/// last reported, else as the last run left it.
class _PanelStatus extends ConsumerWidget {
  const _PanelStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (run, capturing) = ref.watch(
      flatWizardProvider.select((s) => (s.panel, s.isCapturing)),
    );
    final device = ref.watch(coverCalibratorStateProvider);
    final deviceId = device.deviceId;
    final connected = deviceId != null &&
        device.connectionState == DeviceConnectionState.connected;
    // The device's own reading: the host polls it, a linked client mirrors it.
    final reading = connected
        ? ref
            .watch(equipmentCoverCalibratorCapabilitiesProvider(deviceId))
            .valueOrNull
        : null;
    final live = reading == null
        ? null
        : FlatPanelView(
            name: device.deviceName ?? 'Flat panel',
            cover: reading.coverStatus ?? CoverStatus.unknown,
            light: reading.calibratorStatus ?? CalibratorStatus.unknown,
            brightness: reading.brightness,
            maxBrightness: reading.maxBrightness,
          );
    final view = capturing ? (run ?? live) : (live ?? run);
    if (view == null) return const SizedBox.shrink();
    return KeyValueList(
      rows: [
        ('Panel', view.name),
        ('Cover', _flatPanelCoverLabel(view.cover)),
        ('Light', _flatPanelLightLabel(view)),
        if (view.activity != null) ('Now', view.activity!),
      ],
    );
  }
}

/// The cover's state in plain words.
String _flatPanelCoverLabel(CoverStatus cover) => switch (cover) {
      CoverStatus.notPresent => 'No cover',
      CoverStatus.closed => 'Closed',
      CoverStatus.moving => 'Moving',
      CoverStatus.open => 'Open',
      CoverStatus.unknown => 'Not known',
      CoverStatus.error => 'Error',
    };

/// The light's state in plain words, with its brightness when it is on.
String _flatPanelLightLabel(FlatPanelView view) => switch (view.light) {
      CalibratorStatus.notPresent => 'No light',
      CalibratorStatus.off => 'Off',
      CalibratorStatus.notReady => 'Settling',
      CalibratorStatus.ready => switch ((view.brightness, view.maxBrightness)) {
          (final int b, final int max) when max > 0 => 'On at $b of $max',
          (final int b, _) => 'On at $b',
          _ => 'On',
        },
      CalibratorStatus.unknown => 'Not known',
      CalibratorStatus.error => 'Error',
    };

String _lightSourceLabel(FlatLightSource source) => switch (source) {
      FlatLightSource.panel => 'Flat panel',
      FlatLightSource.manual => 'Light already on',
    };
