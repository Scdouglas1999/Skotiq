import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/filters.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../services/live_stack_color_provider.dart';
import '../image_preview/preview_viewport.dart';
import 'live_stack_rgba_image.dart';
import 'live_stack_formatters.dart';

class LiveStackColorControls extends ConsumerWidget {
  const LiveStackColorControls(
      {super.key,
      this.showMode = true,
      this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 6)});

  /// Whether the Preview dropdown leads the row. A caller that already
  /// offers the view modes, such as Tonight's stack bar, leaves it out.
  final bool showMode;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final choice = ref.watch(liveStackColorChoiceProvider);
    final stack = ref.watch(liveStackingProvider);
    final keys = liveMonoFilterKeys(stack).toList();
    final resolved = choice.resolve(keys);
    final requested = choice.requested;
    void choose(LiveStackViewMode mode, ColorSlots custom) {
      ref.read(liveStackColorChoiceProvider.notifier).state =
          LiveStackColorChoice(mode: mode, custom: custom);
    }

    ColorSlots displayed() => (
          red: resolved.red ?? requested.red,
          green: resolved.green ?? requested.green,
          blue: resolved.blue ?? requested.blue,
          luminance: resolved.luminance ?? requested.luminance,
        );
    return Padding(
      padding: padding,
      child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: 8,
          runSpacing: 6,
          children: [
            if (showMode)
              SizedBox(
                  width: 126,
                  child: SkotiqDropdown.of<LiveStackViewMode>(
                    key: const ValueKey('live-stack-view'),
                    label: 'Preview',
                    value: choice.mode,
                    options: LiveStackViewMode.values,
                    labelOf: (mode) => mode.label,
                    dense: true,
                    onChanged: (mode) {
                      var custom = choice.custom;
                      if (mode == LiveStackViewMode.custom &&
                          ColorChannel.values
                              .every((c) => custom.at(c) == null)) {
                        custom = choice.mode == LiveStackViewMode.single
                            ? const LiveStackColorChoice(
                                    mode: LiveStackViewMode.rgb)
                                .resolve(keys)
                            : displayed();
                      }
                      choose(mode, custom);
                    },
                  )),
            if (choice.mode != LiveStackViewMode.single) ...[
              for (final channel in ColorChannel.values)
                Builder(builder: (context) {
                  final value = displayed().at(channel);
                  final options = <String?>[
                    null,
                    ...keys,
                    if (value != null && !keys.contains(value)) value
                  ];
                  return SizedBox(
                      width: 110,
                      child: SkotiqDropdown.of<String?>(
                        key: ValueKey('live-stack-channel-${channel.name}'),
                        label: channel.label,
                        value: value,
                        options: options,
                        labelOf: (value) => value == null
                            ? (channel == ColorChannel.luminance
                                ? 'None'
                                : 'Choose…')
                            : liveStackFilterDisplayName(value),
                        dense: true,
                        onChanged: (key) => choose(LiveStackViewMode.custom,
                            displayed().assign(channel, key)),
                      ));
                }),
              SkotiqMenuButton<(ColorChannel, ColorChannel)>(
                tooltip: 'Swap color channels',
                icon: Icons.swap_horiz,
                size: IconButtonSize.sm,
                onSelected: (pair) {
                  final slots = displayed();
                  choose(
                      LiveStackViewMode.custom,
                      slots
                          .assign(pair.$1, slots.at(pair.$2))
                          .assign(pair.$2, slots.at(pair.$1)));
                },
                entries: [
                  for (final pair in const [
                    (ColorChannel.red, ColorChannel.green),
                    (ColorChannel.red, ColorChannel.blue),
                    (ColorChannel.green, ColorChannel.blue)
                  ])
                    SkotiqMenuChoice(pair,
                        'Swap ${pair.$1.label.toLowerCase()} and ${pair.$2.label.toLowerCase()}'),
                ],
              ),
            ],
          ]),
    );
  }
}

/// Zoom and pan a caller keeps for [LiveStackColorCanvas], so one view
/// carries across its filter and color stacks.
@immutable
class LiveStackCanvasView {
  const LiveStackCanvasView({
    required this.zoom,
    required this.pan,
    required this.onZoom,
    required this.onPan,
  });

  final double zoom;
  final Offset pan;

  /// Multiplies the zoom by a factor.
  final ValueChanged<double> onZoom;

  /// Moves the view by a delta.
  final ValueChanged<Offset> onPan;
}

class LiveStackColorCanvas extends ConsumerStatefulWidget {
  const LiveStackColorCanvas({super.key, this.view});

  /// Zoom and pan the caller holds; it then shows the mode and the fit
  /// control itself. Null keeps both here.
  final LiveStackCanvasView? view;

  @override
  ConsumerState<LiveStackColorCanvas> createState() =>
      _LiveStackColorCanvasState();
}

class _LiveStackColorCanvasState extends ConsumerState<LiveStackColorCanvas> {
  double _zoom = 1;
  Offset _pan = Offset.zero;
  void _changeZoom(double factor) =>
      setState(() => _zoom = (_zoom * factor).clamp(.25, 8));

  @override
  Widget build(BuildContext context) {
    final choice = ref.watch(liveStackColorChoiceProvider);
    final stack = ref.watch(liveStackingProvider);
    final image = ref.watch(liveStackColorImageProvider);
    final keys = liveMonoFilterKeys(stack).toList();
    final resolved = choice.resolve(keys);
    final needed = <String>[];
    final ambiguous = <String>[];
    for (final channel in ColorChannel.values) {
      final wanted = choice.requested.at(channel);
      if (resolved.at(channel) != null ||
          (channel == ColorChannel.luminance && wanted == null)) {
        continue;
      }
      if (wanted != null &&
          choice.mode != LiveStackViewMode.custom &&
          isAmbiguousFilter(wanted, keys)) {
        ambiguous.add(wanted);
      } else {
        needed.add(wanted ?? channel.label.toLowerCase());
      }
    }
    if (needed.isNotEmpty || ambiguous.isNotEmpty) {
      final messages = [
        if (needed.isNotEmpty) 'Waiting for ${needed.toSet().join(', ')}.',
        if (ambiguous.isNotEmpty)
          'Choose a stack for ${ambiguous.toSet().join(', ')}. More than one filter matches.',
        if (keys.isNotEmpty)
          'Available: ${keys.map(liveStackFilterDisplayName).join(', ')}.',
        if (keys.isEmpty) 'Color preview uses single-channel filter stacks.',
      ];
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(messages.join('\n'), textAlign: TextAlign.center)));
    }
    final frame = image.frame;
    Widget message() => Center(
        child: Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(image.error == null
                      ? 'Aligning color channels…'
                      : userFacingError(image.error!)),
                  if (image.error != null)
                    TextButton(
                        onPressed: ref
                            .read(liveStackColorImageProvider.notifier)
                            .retry,
                        child: const Text('Retry')),
                ])));
    if (frame == null) return message();
    final view = widget.view;
    return Stack(fit: StackFit.expand, children: [
      RgbaImageSource(
          rgba: frame.rgba,
          width: frame.width,
          height: frame.height,
          builder: (context, image) => PreviewViewport(
              image: image,
              zoomLevel: view?.zoom ?? _zoom,
              panOffset: view?.pan ?? _pan,
              onZoomIn: () => (view?.onZoom ?? _changeZoom)(1.25),
              onZoomOut: () => (view?.onZoom ?? _changeZoom)(.8),
              onPanUpdate:
                  view?.onPan ?? (delta) => setState(() => _pan += delta))),
      if (view == null)
        Positioned(
            right: 10,
            top: 8,
            child: Glass(
                child: Padding(
                    padding:
                        const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                    child: Text(
                        '${choice.mode.label}${image.updating ? ' · Updating…' : ''}',
                        style: SkotiqTypography.caption)))),
      if (view == null && (_zoom != 1 || _pan != Offset.zero))
        Positioned(
            right: 10,
            bottom: 8,
            child: TextButton(
                onPressed: () => setState(() {
                      _zoom = 1;
                      _pan = Offset.zero;
                    }),
                child: const Text('Fit'))),
      if (image.error != null)
        Align(
            alignment: Alignment.bottomCenter,
            child: Material(child: message())),
    ]);
  }
}
