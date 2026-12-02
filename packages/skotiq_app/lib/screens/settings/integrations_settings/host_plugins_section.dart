part of '../integrations_settings.dart';

/// The plugins built into the linked imaging host, read from it.
final _hostPluginsProvider =
    FutureProvider.autoDispose<List<RemotePluginManifest>>((ref) async {
  final host = ref.watch(linkedHostPluginsProvider);
  if (host == null) return const [];
  final plugins = await host.listPlugins();
  // Archives older builds left cannot run; only the built-in plugins can be
  // turned on or off.
  return [
    for (final plugin in plugins)
      if (plugin.runtimeLoaded) plugin,
  ];
});

/// The imaging host's plugins on a linked client: each one's state, and a
/// switch that turns it on or off on the host.
class _HostPluginsSection extends ConsumerWidget {
  const _HostPluginsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plugins = ref.watch(_hostPluginsProvider);
    return SettingsSection(
      title: IntegrationsRows.pluginsImagingComputer.title,
      // Where an admin link turns the host's plugins on or off, in place of
      // this machine's plugin rows and the unlinked notice.
      standsInFor: const [
        IntegrationsRows.imagingHost,
        IntegrationsRows.managedImagingHost,
        IntegrationsRows.turningPluginsOff,
        ..._localPluginRows,
      ],
      children: [
        ...switch (plugins) {
          AsyncValue(:final List<RemotePluginManifest> value) => [
              if (value.isEmpty)
                SettingRow(
                  title: IntegrationsRows.noPlugins.title,
                  subtitle: IntegrationsRows.noPlugins.subtitle,
                  trailing: const SizedBox.shrink(),
                ),
              for (final plugin in value) _HostPluginRow(plugin: plugin),
            ],
          AsyncValue(:final Object error) => [
              SettingRow(
                title: IntegrationsRows.couldNotReadPlugins.title,
                subtitle: '$error',
                trailing: SkotiqButton(
                  label: 'Retry',
                  variant: ButtonVariant.secondary,
                  size: ButtonSize.small,
                  onPressed: () => ref.invalidate(_hostPluginsProvider),
                ),
                stackWhenNarrow: true,
              ),
            ],
          _ => [
              SettingRow(
                title: IntegrationsRows.readingPlugins.title,
                trailing: const SizedBox.shrink(),
              ),
            ],
        },
      ],
    );
  }
}

class _HostPluginRow extends ConsumerStatefulWidget {
  const _HostPluginRow({required this.plugin});

  final RemotePluginManifest plugin;

  @override
  ConsumerState<_HostPluginRow> createState() => _HostPluginRowState();
}

class _HostPluginRowState extends ConsumerState<_HostPluginRow> {
  bool _busy = false;

  Future<void> _onChanged(bool next) async {
    final host = ref.read(linkedHostPluginsProvider);
    if (host == null || _busy) return;
    setState(() => _busy = true);
    try {
      next
          ? await host.enablePlugin(widget.plugin.id)
          : await host.disablePlugin(widget.plugin.id);
      ref.invalidate(_hostPluginsProvider);
    } catch (error) {
      if (!mounted) return;
      await ErrorDialog.show(
        context,
        title: 'Could not update plugin',
        message: 'The imaging computer could not '
            '${next ? 'turn on' : 'turn off'} ${widget.plugin.name}. Its '
            'state is unchanged.',
        technicalDetails: '$error',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final plugin = widget.plugin;
    final error = plugin.loadError;
    return SettingRow(
      title: plugin.name,
      subtitle: error ?? plugin.description,
      trailing: SkotiqSwitch(
        value: plugin.enabled,
        enabled: plugin.canEnable && !_busy,
        onChanged: _onChanged,
      ),
    );
  }
}
