import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/filters.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart' show LiveStackColorRenderer;

enum LiveStackViewMode {
  single('Single filter'),
  rgb('RGB'),
  lrgb('LRGB'),
  sho('SHO'),
  custom('Custom color');

  const LiveStackViewMode(this.label);
  final String label;
}

enum ColorChannel {
  red('Red'),
  green('Green'),
  blue('Blue'),
  luminance('Luminance');

  const ColorChannel(this.label);
  final String label;
}

typedef ColorSlots = ({
  String? red,
  String? green,
  String? blue,
  String? luminance
});
const ColorSlots _empty = (red: null, green: null, blue: null, luminance: null);

extension ColorSlotAccess on ColorSlots {
  String? at(ColorChannel c) => switch (c) {
        ColorChannel.red => red,
        ColorChannel.green => green,
        ColorChannel.blue => blue,
        ColorChannel.luminance => luminance,
      };

  ColorSlots assign(ColorChannel c, String? key) => (
        red: c == ColorChannel.red ? key : red,
        green: c == ColorChannel.green ? key : green,
        blue: c == ColorChannel.blue ? key : blue,
        luminance: c == ColorChannel.luminance ? key : luminance,
      );
}

class LiveStackColorChoice {
  final LiveStackViewMode mode;
  final ColorSlots custom;
  const LiveStackColorChoice(
      {this.mode = LiveStackViewMode.single, this.custom = _empty});

  ColorSlots get requested => switch (mode) {
        LiveStackViewMode.single => _empty,
        LiveStackViewMode.rgb => (
            red: 'R',
            green: 'G',
            blue: 'B',
            luminance: null
          ),
        LiveStackViewMode.lrgb => (
            red: 'R',
            green: 'G',
            blue: 'B',
            luminance: 'L'
          ),
        LiveStackViewMode.sho => (
            red: 'SII',
            green: 'Ha',
            blue: 'OIII',
            luminance: null
          ),
        LiveStackViewMode.custom => custom,
      };

  ColorSlots resolve(Iterable<String> keys) {
    final available = keys.toList(growable: false);
    String? match(String? name) {
      if (name == null) return null;
      return mode == LiveStackViewMode.custom
          ? (available.contains(name) ? name : null)
          : matchingFilterName(name, available);
    }

    final wanted = requested;
    return (
      red: match(wanted.red),
      green: match(wanted.green),
      blue: match(wanted.blue),
      luminance: match(wanted.luminance)
    );
  }
}

final liveStackColorChoiceProvider =
    StateProvider<LiveStackColorChoice>((ref) => const LiveStackColorChoice());

Iterable<String> liveMonoFilterKeys(LiveStackingState stack) =>
    stack.availableFilters.where((key) =>
        stack.filterStacks[key]!.channels == 1 &&
        stack.filterStacks[key]!.stats.stackedFrameCount > 0);

typedef _Source = ({String key, int revision, int frames});
typedef _ColorRequest = ({
  _Source red,
  _Source green,
  _Source blue,
  _Source? luminance,
  LiveStackFraming framing,
});

final _colorRequestProvider = Provider<_ColorRequest?>((ref) {
  final choice = ref.watch(liveStackColorChoiceProvider);
  if (choice.mode == LiveStackViewMode.single) return null;
  final stack = ref.watch(liveStackingProvider);
  if (stack.status != LiveStackingStatus.running) return null;
  final slots = choice.resolve(liveMonoFilterKeys(stack));
  if (slots.red == null ||
      slots.green == null ||
      slots.blue == null ||
      (choice.requested.luminance != null && slots.luminance == null)) {
    return null;
  }
  _Source source(String key) {
    final slot = stack.filterStacks[key]!;
    return (
      key: key,
      revision: slot.hostRevision ?? slot.revision,
      frames: slot.stats.stackedFrameCount
    );
  }

  return (
    red: source(slots.red!),
    green: source(slots.green!),
    blue: source(slots.blue!),
    luminance: slots.luminance == null ? null : source(slots.luminance!),
    framing: stack.config.framing
  );
});

class LiveStackColorImage {
  final StretchedPreviewFrame? frame;
  final bool updating;
  final Object? error;
  const LiveStackColorImage({this.frame, this.updating = false, this.error});
}

/// One render at a time. New frames replace queued work while the last image
/// stays visible. Changing the host, framing or mapping discards old pixels.
class LiveStackColorController extends StateNotifier<LiveStackColorImage> {
  LiveStackColorController(this._renderer) : super(const LiveStackColorImage());
  final LiveStackColorRenderer _renderer;
  _ColorRequest? _wanted;
  bool _busy = false;
  int _generation = 0;
  Timer? _timer;

  void _request(_ColorRequest? next) {
    final previous = _wanted;
    if (previous == next) return;
    _wanted = next;
    final changedMap = previous?.red.key != next?.red.key ||
        previous?.green.key != next?.green.key ||
        previous?.blue.key != next?.blue.key ||
        previous?.luminance?.key != next?.luminance?.key ||
        previous?.framing != next?.framing;
    if (changedMap) _generation++;
    if (next == null) _timer?.cancel();
    state = LiveStackColorImage(
        frame: changedMap ? null : state.frame, updating: next != null);
    if (next != null && !_busy) _schedule();
  }

  void retry() {
    if (_wanted == null || _busy) return;
    state = LiveStackColorImage(frame: state.frame, updating: true);
    _schedule();
  }

  void _schedule() {
    if (_timer?.isActive == true) return;
    _timer = Timer(const Duration(milliseconds: 180), _render);
  }

  Future<void> _render() async {
    final request = _wanted;
    if (request == null || _busy) return;
    _busy = true;
    final generation = _generation;
    final previousFrame = state.frame;
    try {
      final frame = await _renderer(
          red: request.red.key,
          green: request.green.key,
          blue: request.blue.key,
          luminance: request.luminance?.key,
          maxDimension: 1536);
      if (!mounted || generation != _generation) return;
      if (frame.width <= 0 ||
          frame.height <= 0 ||
          frame.rgba.length != frame.width * frame.height * 4) {
        throw const FormatException(
            'The host returned an incomplete color preview.');
      }
      state = LiveStackColorImage(frame: frame, updating: _wanted != request);
    } catch (error) {
      if (mounted && generation == _generation) {
        state = LiveStackColorImage(
            frame: previousFrame, error: error, updating: _wanted != request);
      }
    } finally {
      _busy = false;
      if (mounted &&
          _wanted != null &&
          (request != _wanted || generation != _generation)) {
        _schedule();
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

final liveStackColorImageProvider = StateNotifierProvider.autoDispose<
    LiveStackColorController, LiveStackColorImage>((ref) {
  final controller =
      LiveStackColorController(ref.watch(liveStackColorRendererProvider));
  ref.listen(_colorRequestProvider, (_, next) => controller._request(next),
      fireImmediately: true);
  return controller;
});
