import 'dart:typed_data';

import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:path/path.dart' as p;

import '../utils/logging_service.dart';
import '../backend/network_backend.dart';
import '../models/calibration/flat_reference.dart';
import '../models/imaging/live_stacking_models.dart';

typedef LiveStackColorRenderer =
    Future<StretchedPreviewFrame> Function({
      required String red,
      required String green,
      required String blue,
      String? luminance,
      required int maxDimension,
    });

Future<StretchedPreviewFrame> renderLocalLiveStackColor({
  required String red,
  required String green,
  required String blue,
  String? luminance,
  required int maxDimension,
}) async {
  final frame = await bridge.apiStackingRenderColorPreview(
    red: red,
    green: green,
    blue: blue,
    luminance: luminance,
    maxDimension: maxDimension,
  );
  return StretchedPreviewFrame(
    width: frame.width,
    height: frame.height,
    channels: frame.channels,
    originX: frame.originX,
    originY: frame.originY,
    referenceWidth: frame.referenceWidth,
    referenceHeight: frame.referenceHeight,
    rgba: frame.rgba,
  );
}

/// The live stacker of the imaging host: this process's native stacker
/// ([LocalLiveStackingService]) or the linked host's
/// ([LinkedLiveStackingService]), chosen once by `liveStackingServiceProvider`.
///
/// The stacking engine aligns and averages incoming frames in real time,
/// providing a continuously improving preview for EAA and outreach. Every
/// stack operation takes an optional `filterKey`: null means the active
/// slot, a key means that filter's slot.
///
/// Only what both stackers do is here. Raw-pixel starts and adds, the native
/// render of a slot, the FITS master and the engine's liveness are this
/// process's engine only, on [LocalLiveStackingService].
abstract interface class LiveStackingService {
  /// Whether the stack lives on a linked imaging host rather than here.
  bool get readsHost;

  /// Start live stacking with a reference image file.
  ///
  /// The reference frame defines the coordinate system; all subsequent frames
  /// are star-matched and aligned to it. Here a reference is required; a
  /// linked host also arms without one (the next frame it captures becomes
  /// the reference), and its reference is a host path.
  Future<LiveStackingStats> start({
    String? referenceImagePath,
    LiveStackingConfig config = const LiveStackingConfig(),
    String? filterKey,
  });

  /// Add a frame to the stack from a file path and return the stacked
  /// result.
  ///
  /// A refusal (alignment residual too high, too few stars, wrong dimensions)
  /// arrives as [LiveStackingFrameRejected] carrying the engine's own tally,
  /// so the rejection is countable rather than invisible.
  Future<LiveStackingResult> addFrameFromFile(
    String imagePath, {
    String? filterKey,
  });

  /// The current stacked result without adding a frame.
  Future<LiveStackingResult> getCurrentResult({String? filterKey});

  Future<LiveStackingStats> getStats({String? filterKey});

  /// Apply runtime-mutable config changes to the running stack(s) without
  /// resetting accumulated frames. [editedFrom] is the config the edit was
  /// made on; a linked host is sent only what the edit changed.
  Future<void> updateLiveConfig(
    LiveStackingConfig config, {
    LiveStackingConfig? editedFrom,
    String? filterKey,
  });

  /// Reset the stacker, clearing accumulated data but keeping the reference.
  Future<void> reset({String? filterKey});

  /// Stop live stacking and release its resources.
  Future<void> stop({String? filterKey});

  /// The file name a saved master is offered under: `.fits`. On a linked
  /// client the host writes that master and the client copies it
  /// (`LiveStackMasterSaver`); this service there writes only the render.
  String masterFileName({
    required int frames,
    String? filterKey,
    required DateTime at,
  });

  /// Write the accumulated stacked master to [filePath].
  ///
  /// Reads the result out of the stacker first, so this is safe to call
  /// immediately before [stop] (which releases the accumulator and with it
  /// every stacked pixel).
  ///
  /// A `.png` destination writes the rendered image (16-bit linear for mono,
  /// stretched RGBA for color), which is what the preview shows. A `.fits` /
  /// `.fit` / `.fts` destination, and one with no extension, is the FITS
  /// master where the stack accumulates in this process; on a linked client
  /// no extension is the render and a FITS name is refused. Anything else
  /// raises [LiveStackingMasterFormatUnsupported].
  Future<LiveStackingMasterSave> saveMaster({
    required String filePath,
    String? filterKey,
  });
}

/// This process's native live stacker.
class LocalLiveStackingService implements LiveStackingService {
  final LoggingService _logger;
  final SaveStackMasterFits _saveFitsMaster;

  final Future<FlatReference?> Function(String path, String? filter)?
  _findFlatForLight;
  final Future<FlatReference?> Function(int width, int height, String? filter)?
  _findFlatForCapture;
  final Future<String?> Function(String path)? _findDarkForLight;
  final _lastDark = <String?, String?>{};
  final _temporalEnabled = <String?, bool>{};
  String? _activeSlot;
  final _lastReference = <String?, String?>{};

  /// The flat each slot's latest frame was corrected with, by the keys of
  /// [_temporalEnabled].
  final _appliedFlat = <String?, FlatReference?>{};

  /// [stats] of [slot] with the flat its latest frame was corrected with.
  LiveStackingStats _withFlat(String? slot, LiveStackingStats stats) =>
      stats.withFlat(_appliedFlat[slot]);
  bool _enabledFor(String? filterKey) =>
      _temporalEnabled[explicitLiveStackFilterKey(filterKey) ?? _activeSlot] ??
      _temporalEnabled[null] ??
      false;

  FlatReference? _recordReference(String? filter, FlatReference? flat) {
    final path = flat?.path;
    if (!_lastReference.containsKey(filter) || _lastReference[filter] != path) {
      _lastReference[filter] = path;
      final age = flat?.ageAtLight;
      _logger.info(
        flat == null
            ? 'Temporal Flats found no compatible flat for ${filter ?? "this stack"}.'
            : 'Temporal Flats reference: $path, flats taken '
                  '${flat.takenTo.toIso8601String()}'
                  '${age == null ? '' : ', ${age.inDays} days before the light'}',
        source: 'LiveStackingService',
      );
    }
    return flat;
  }

  LocalLiveStackingService(
    this._logger, {
    Future<FlatReference?> Function(String path, String? filter)?
    findFlatForLight,
    Future<FlatReference?> Function(int width, int height, String? filter)?
    findFlatForCapture,
    Future<String?> Function(String path)? findDarkForLight,
    SaveStackMasterFits? saveFitsMaster,
  }) : _findFlatForLight = findFlatForLight,
       _findFlatForCapture = findFlatForCapture,
       _findDarkForLight = findDarkForLight,
       _saveFitsMaster = saveFitsMaster ?? bridge.apiStackingSaveMasterFits;

  Future<FlatReference?> _flatForLight(
    String path,
    String? filter,
    bool enabled,
  ) async {
    if (!enabled) return null;
    try {
      return _recordReference(
        filter,
        await _findFlatForLight?.call(path, filter),
      );
    } catch (error) {
      _logger.warning(
        'Temporal Flats lookup failed for $path: $error',
        source: 'LiveStackingService',
      );
      return null;
    }
  }

  Future<String?> _darkForLight(
    String path,
    String? filter,
    String? flat,
  ) async {
    if (flat == null) return null;
    try {
      final dark = await _findDarkForLight?.call(path);
      if (dark != null && _lastDark[filter] != dark) {
        _logger.info(
          'Temporal Flats master dark: $dark',
          source: 'LiveStackingService',
        );
      }
      _lastDark[filter] = dark;
      return dark;
    } catch (error) {
      _logger.warning(
        'Temporal Flats master dark lookup failed for $path: $error',
        source: 'LiveStackingService',
      );
      return null;
    }
  }

  Future<FlatReference?> _flatForCapture(
    int width,
    int height,
    String? filter,
    bool enabled,
  ) async {
    if (!enabled) return null;
    try {
      return _recordReference(
        filter,
        await _findFlatForCapture?.call(width, height, filter),
      );
    } catch (error) {
      _logger.warning(
        'Temporal Flats lookup failed for capture: $error',
        source: 'LiveStackingService',
      );
      return null;
    }
  }

  @override
  bool get readsHost => false;

  @override
  Future<LiveStackingStats> start({
    String? referenceImagePath,
    LiveStackingConfig config = const LiveStackingConfig(),
    String? filterKey,
  }) async {
    if (referenceImagePath == null) {
      throw StateError(
        'Live stacking on the imaging host starts from a reference frame.',
      );
    }
    _logger.info(
      'Starting live stacking from file: $referenceImagePath'
      '${filterKey != null ? ' (filter=$filterKey)' : ''}',
      source: 'LiveStackingService',
    );
    final flat = await _flatForLight(
      referenceImagePath,
      filterKey,
      config.temporalFlatsEnabled,
    );
    final result = await bridge.apiStackingStart(
      filterKey: _startSlot(filterKey),
      referenceImagePath: referenceImagePath,
      config: config.toBridge(temporalFlatReference: flat?.path),
      temporalDarkReference: await _darkForLight(
        referenceImagePath,
        filterKey,
        flat?.path,
      ),
    );
    _activeSlot = _startSlot(filterKey);
    _temporalEnabled[_activeSlot] = config.temporalFlatsEnabled;
    // A start without a filter fills the slot of the reference's own one.
    _appliedFlat[_activeSlot] = flat;
    _appliedFlat[normalizeLiveStackFilterKey(result.filter)] = flat;
    return _withFlat(_activeSlot, LiveStackingStats.fromBridge(result));
  }

  /// Start live stacking from raw pixel data in memory.
  ///
  /// Used when the reference frame is already captured and available as u16
  /// data carrying [pedestal] ADU (0 for none), which the stacker takes out.
  Future<LiveStackingStats> startFromData({
    required int width,
    required int height,
    required List<int> data,
    double pedestal = 0.0,
    LiveStackingConfig config = const LiveStackingConfig(),
    String? filterKey,
  }) async {
    _logger.info(
      'Starting live stacking from data: ${width}x$height',
      source: 'LiveStackingService',
    );
    final flat = await _flatForCapture(
      width,
      height,
      filterKey,
      config.temporalFlatsEnabled,
    );
    final result = await bridge.apiStackingStartFromData(
      filterKey: _startSlot(filterKey),
      width: width,
      height: height,
      data: data,
      pedestal: pedestal,
      config: config.toBridge(temporalFlatReference: flat?.path),
    );
    _activeSlot = _startSlot(filterKey);
    _temporalEnabled[_activeSlot] = config.temporalFlatsEnabled;
    // A start without a filter fills the slot of the reference's own one.
    _appliedFlat[_activeSlot] = flat;
    _appliedFlat[normalizeLiveStackFilterKey(result.filter)] = flat;
    return _withFlat(_activeSlot, LiveStackingStats.fromBridge(result));
  }

  @override
  Future<LiveStackingResult> addFrameFromFile(
    String imagePath, {
    String? filterKey,
  }) {
    _logAdd(_logger, imagePath, filterKey);
    return _asCountedRejection(() async {
      final enabled = _enabledFor(filterKey);
      final flat = await _flatForLight(imagePath, filterKey, enabled);
      final result = await bridge.apiStackingAddFrame(
        filterKey: explicitLiveStackFilterKey(filterKey),
        imagePath: imagePath,
        temporalFlatReference: flat?.path,
        temporalDarkReference: await _darkForLight(
          imagePath,
          filterKey,
          flat?.path,
        ),
      );
      return _added(result, enabled, flat);
    }, () => getStats(filterKey: filterKey));
  }

  /// Add a frame to the stack from raw pixel data carrying [pedestal] ADU.
  Future<LiveStackingResult> addFrameFromData({
    required int width,
    required int height,
    required List<int> data,
    double pedestal = 0.0,
    String? filterKey,
  }) {
    return _asCountedRejection(() async {
      final enabled = _enabledFor(filterKey);
      final flat = await _flatForCapture(width, height, filterKey, enabled);
      final result = await bridge.apiStackingAddFrameFromData(
        filterKey: explicitLiveStackFilterKey(filterKey),
        width: width,
        height: height,
        data: data,
        pedestal: pedestal,
        temporalFlatReference: flat?.path,
      );
      return _added(result, enabled, flat);
    }, () => getStats(filterKey: filterKey));
  }

  /// [result] of a frame that joined its slot, corrected with [flat].
  LiveStackingResult _added(
    bridge.ApiLiveStackingResult result,
    bool enabled,
    FlatReference? flat,
  ) {
    _activeSlot = result.filterKey;
    _temporalEnabled[_activeSlot] = enabled;
    _appliedFlat[_activeSlot] = flat;
    return _withSlotFlat(LiveStackingResult.fromBridge(result));
  }

  /// [result] with the flat of its slot in its stats.
  LiveStackingResult _withSlotFlat(LiveStackingResult result) =>
      LiveStackingResult(
        width: result.width,
        height: result.height,
        originX: result.originX,
        originY: result.originY,
        referenceWidth: result.referenceWidth,
        referenceHeight: result.referenceHeight,
        channels: result.channels,
        data: result.data,
        stats: _withFlat(result.filterKey, result.stats),
        filterKey: result.filterKey,
        revision: result.revision,
        lastEvent: result.lastEvent,
        binning: result.binning,
      );

  /// With [maxDimension] the pixels are binned by a whole factor until
  /// neither side exceeds it ([LiveStackingResult.binning]).
  @override
  Future<LiveStackingResult> getCurrentResult({
    String? filterKey,
    int? maxDimension,
  }) async {
    final result = await bridge.apiStackingGetResult(
      filterKey: explicitLiveStackFilterKey(filterKey),
      maxDimension: maxDimension,
    );
    return _withSlotFlat(LiveStackingResult.fromBridge(result));
  }

  /// Render a downscaled, progressive-STF-stretched RGBA8 preview directly from
  /// an active native live stack slot on a background worker thread (cached per
  /// revision and [maxDimension]), avoiding full-resolution u16 FFI copies.
  Future<StretchedPreviewFrame> renderStackPreviewRgba({
    String? filterKey,
    int maxDimension = 2048,
  }) async {
    final result = await bridge.apiStackingRenderPreviewRgba(
      filterKey: explicitLiveStackFilterKey(filterKey),
      maxDimension: maxDimension,
    );
    return StretchedPreviewFrame(
      width: result.width,
      height: result.height,
      channels: result.channels,
      rgba: result.rgba,
      originX: result.originX,
      originY: result.originY,
      referenceWidth: result.referenceWidth,
      referenceHeight: result.referenceHeight,
    );
  }

  @override
  String masterFileName({
    required int frames,
    String? filterKey,
    required DateTime at,
  }) => liveStackMasterFileName(
    frames: frames,
    filterKey: filterKey,
    at: at,
    extension: 'fits',
  );

  @override
  Future<LiveStackingMasterSave> saveMaster({
    required String filePath,
    String? filterKey,
  }) async {
    final trimmed = filePath.trim();
    final requested = _requestedMasterExtension(trimmed);
    if (requested == '.png') {
      return _saveRender(this, _logger, trimmed, filterKey: filterKey);
    }
    return _saveFitsMasterTo(
      requested.isEmpty ? p.setExtension(trimmed, '.fits') : trimmed,
      filterKey: filterKey,
    );
  }

  /// Write the native stacker's accumulated master to [target] as FITS.
  ///
  /// The stacker owns both the accumulator and the provenance the header is
  /// built from, so it writes the file itself.
  Future<LiveStackingMasterSave> _saveFitsMasterTo(
    String target, {
    String? filterKey,
  }) async {
    _logger.info(
      'Saving stacked FITS master to $target (filter=${filterKey ?? "active"})',
      source: 'LiveStackingService',
    );
    final master = await _saveFitsMaster(
      filterKey: explicitLiveStackFilterKey(filterKey),
      filePath: target,
    );
    _logger.info(
      'Stacked FITS master written: ${master.filePath} '
      '(${master.stackedFrameCount} frames, '
      '${master.totalIntegrationSecs.toStringAsFixed(1)} s integration)',
      source: 'LiveStackingService',
    );
    return LiveStackingMasterSave(
      filePath: master.filePath,
      stackedFrameCount: master.stackedFrameCount,
      format: LiveStackingMasterFormat.fitsMaster,
      totalIntegrationSecs: master.totalIntegrationSecs,
      dateObs: master.dateObs,
    );
  }

  @override
  Future<LiveStackingStats> getStats({String? filterKey}) async {
    final key = explicitLiveStackFilterKey(filterKey);
    final result = await bridge.apiStackingGetStats(filterKey: key);
    return _withFlat(key ?? _activeSlot, LiveStackingStats.fromBridge(result));
  }

  @override
  Future<void> updateLiveConfig(
    LiveStackingConfig config, {
    LiveStackingConfig? editedFrom,
    String? filterKey,
  }) async {
    await bridge.apiStackingUpdateConfig(
      filterKey: filterKey,
      config: config.toBridge(),
    );
  }

  @override
  Future<void> reset({String? filterKey}) async {
    _logReset(_logger, filterKey);
    await bridge.apiStackingReset(
      filterKey: explicitLiveStackFilterKey(filterKey),
    );
  }

  @override
  Future<void> stop({String? filterKey}) async {
    _logStop(_logger, filterKey);
    await bridge.apiStackingStop(filterKey: filterKey);
    if (filterKey == null) {
      _temporalEnabled.clear();
      _lastReference.clear();
      _appliedFlat.clear();
      _activeSlot = null;
    } else {
      _temporalEnabled.remove(filterKey);
      _lastReference.remove(filterKey);
      _appliedFlat.remove(filterKey);
      if (_activeSlot == filterKey) {
        _activeSlot = _temporalEnabled.keys.firstOrNull;
      }
    }
  }

  bool get isActive => bridge.apiStackingIsActive();

  int get frameCount => bridge.apiStackingFrameCount();

  /// The slot a start fills: none named takes the reference's own filter,
  /// and a blank or dash selection is the unfiltered slot.
  static String? _startSlot(String? filterKey) =>
      filterKey == null ? null : normalizeLiveStackFilterKey(filterKey);
}

/// The live stacker on a linked client: the imaging host's, reached over
/// `/api/stacking/*`. This process's own native stacker is empty there.
class LinkedLiveStackingService implements LiveStackingService {
  final LoggingService _logger;
  final HostLiveStack _host;

  LinkedLiveStackingService(this._logger, this._host);

  @override
  bool get readsHost => true;

  /// Without [referenceImagePath] the host arms and the next frame it
  /// captures becomes the reference; with one, it is a host path.
  @override
  Future<LiveStackingStats> start({
    String? referenceImagePath,
    LiveStackingConfig config = const LiveStackingConfig(),
    String? filterKey,
  }) {
    _logger.info(
      referenceImagePath == null
          ? 'Arming host-side live stacking'
          : 'Starting live stacking from file: $referenceImagePath'
                '${filterKey != null ? ' (filter=$filterKey)' : ''}',
      source: 'LiveStackingService',
    );
    return _host.stackingStart(
      referencePath: referenceImagePath,
      config: config,
      filterKey: filterKey,
    );
  }

  /// The host adds [imagePath] (a host path) to its active slot; the host
  /// route takes no filter.
  @override
  Future<LiveStackingResult> addFrameFromFile(
    String imagePath, {
    String? filterKey,
  }) {
    _logAdd(_logger, imagePath, filterKey);
    return _asCountedRejection(
      () => _host.stackingAddFrame(
        imagePath,
        filterKey: explicitLiveStackFilterKey(filterKey),
      ),
      () => getStats(filterKey: filterKey),
    );
  }

  /// The host adds [imagePaths] (host paths, oldest first) to its running
  /// stack on its own; this returns once the host has taken them on. Their
  /// pixels reach this client like any other change of the host's stack.
  /// Returns the id of the host's `stacking.add-frames` job.
  Future<String> addFramesOnHost(List<String> imagePaths) async {
    _logger.info(
      'Asking the host to add ${imagePaths.length} frames to its live stack',
      source: 'LiveStackingService',
    );
    return _host.stackingAddFrames(imagePaths);
  }

  /// The host's `stacking.add-frames` job [jobId] at its end.
  Future<RemoteJob> followAddFrames(String jobId) => _host.followJob(
    jobId,
    timeout: const Duration(hours: 2),
    pollInterval: const Duration(seconds: 2),
  );

  @override
  Future<LiveStackingResult> getCurrentResult({String? filterKey}) =>
      _host.stackingGetResult(filterKey: filterKey);

  /// The host's stats route has no filter: its active slot's tally.
  @override
  Future<LiveStackingStats> getStats({String? filterKey}) =>
      _host.stackingGetStats();

  /// The host's config route has no filter: every running slot takes it. A
  /// client that did not arm the host's stack holds its own config, not the
  /// host's, so only the fields the edit changed are sent and the host keeps
  /// the rest.
  @override
  Future<void> updateLiveConfig(
    LiveStackingConfig config, {
    LiveStackingConfig? editedFrom,
    String? filterKey,
  }) async {
    final changes = editedFrom == null
        ? config.toWireJson()
        : config.wireChangesFrom(editedFrom);
    if (changes.isEmpty) return;
    await _host.stackingUpdateConfig(changes);
  }

  @override
  Future<void> reset({String? filterKey}) async {
    _logReset(_logger, filterKey);
    await _host.stackingReset(filterKey: filterKey);
  }

  @override
  Future<void> stop({String? filterKey}) async {
    _logStop(_logger, filterKey);
    await _host.stackingStop(filterKey: filterKey);
  }

  @override
  String masterFileName({
    required int frames,
    String? filterKey,
    required DateTime at,
  }) => liveStackMasterFileName(
    frames: frames,
    filterKey: filterKey,
    at: at,
    extension: 'fits',
  );

  /// The FITS master is written by the host's stacker, so this client
  /// writes only the render of the pixels the host sent.
  @override
  Future<LiveStackingMasterSave> saveMaster({
    required String filePath,
    String? filterKey,
  }) async {
    final trimmed = filePath.trim();
    final requested = _requestedMasterExtension(trimmed);
    if (requested != '.png' && requested.isNotEmpty) {
      throw LiveStackingMasterFormatUnsupported(
        requested,
        reason:
            'the stack is accumulating on the imaging host, so only the '
            'host can write its FITS master. This client has the pixels but '
            'not the stack',
      );
    }
    return _saveRender(this, _logger, trimmed, filterKey: filterKey);
  }
}

/// Display-ready RGBA8 render of a stacked buffer, by this process's native
/// library.
///
/// The app's shared MAD-based Screen-Transfer-Function auto-stretch (Rust
/// `imaging/src/stretch.rs`), the same curve the image viewer and
/// Stack-and-Share use, so the live preview shows the star field the frames
/// contain. A linear min/max map cannot: on a real light frame the maximum is
/// a saturated star and the minimum is the sky floor.
///
/// [channels] is `1` for a luminance plane (`width * height` u16 samples) or
/// `3` for interleaved RGB16 (`width * height * 3`). Any other value is an
/// error: there is no display layout for it.
Uint8List stretchStackPreview({
  required int width,
  required int height,
  required List<int> data,
  int channels = 1,
}) {
  switch (channels) {
    case 1:
      return bridge.apiAutoStretchImage(
        width: width,
        height: height,
        data: data,
      );
    case 3:
      return bridge.apiAutoStretchColorImage(
        width: width,
        height: height,
        data: data,
      );
    default:
      throw ArgumentError.value(
        channels,
        'channels',
        'auto-stretch supports 1 (luminance) or 3 (interleaved RGB16) '
            'channels only',
      );
  }
}

/// [stretchStackPreview] on the Rust worker pool. When [maxDimension] > 0,
/// images larger than [maxDimension] on their longest edge are
/// area-downsampled in parallel before the stretch.
Future<StretchedPreviewFrame> stretchStackPreviewAsync({
  required int width,
  required int height,
  required List<int> data,
  int channels = 1,
  int maxDimension = 2048,
}) async {
  if (channels != 1 && channels != 3) {
    throw ArgumentError.value(
      channels,
      'channels',
      'auto-stretch supports 1 (luminance) or 3 (interleaved RGB16) '
          'channels only',
    );
  }
  final result = await bridge.apiAutoStretchPreviewAsync(
    width: width,
    height: height,
    channels: channels,
    data: data,
    maxDimension: maxDimension,
  );
  return StretchedPreviewFrame(
    width: result.width,
    height: result.height,
    channels: result.channels,
    rgba: result.rgba,
    originX: result.originX,
    originY: result.originY,
    referenceWidth: result.referenceWidth,
    referenceHeight: result.referenceHeight,
  );
}

void _logAdd(LoggingService logger, String imagePath, String? filterKey) {
  logger.info(
    filterKey != null
        ? 'Adding frame to $filterKey stack: $imagePath'
        : 'Adding frame to stack: $imagePath',
    source: 'LiveStackingService',
  );
}

void _logReset(LoggingService logger, String? filterKey) {
  logger.info(
    'Resetting live stacker${filterKey != null ? ' for $filterKey' : ''}',
    source: 'LiveStackingService',
  );
}

void _logStop(LoggingService logger, String? filterKey) {
  logger.info(
    'Stopping live stacker${filterKey != null ? ' for $filterKey' : ''}',
    source: 'LiveStackingService',
  );
}

/// Run an add-frame call, re-labeling a refusal as
/// [LiveStackingFrameRejected] with the engine's post-refusal statistics.
///
/// The stats read-back is best effort: if it fails too (the stacker was
/// stopped underneath us, the host went away) the original error propagates
/// unchanged.
Future<LiveStackingResult> _asCountedRejection(
  Future<LiveStackingResult> Function() add,
  Future<LiveStackingStats> Function() statsAfter,
) async {
  try {
    return await add();
  } catch (error, stackTrace) {
    final LiveStackingStats stats;
    try {
      stats = await statsAfter();
    } catch (_) {
      Error.throwWithStackTrace(error, stackTrace);
    }
    final refusal = liveStackRefusalOf(error);
    throw LiveStackingFrameRejected(
      reason: refusal?.legacyText ?? error.toString(),
      stats: stats,
      refusal: refusal,
    );
  }
}

/// A saved master's file name: the filter, the UTC time and the frame
/// count, with [extension].
String liveStackMasterFileName({
  required int frames,
  String? filterKey,
  required DateTime at,
  required String extension,
}) {
  final stamp = at
      .toUtc()
      .toIso8601String()
      .replaceAll(':', '-')
      .split('.')
      .first;
  final filterPart =
      filterKey != null &&
          filterKey.isNotEmpty &&
          filterKey != kDefaultLiveStackFilterKey
      ? '${filterKey.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')}_'
      : '';
  return 'live_stack_$filterPart${stamp}Z_${frames}frames.$extension';
}

/// The lower-cased extension of a master destination: `.png`, a FITS
/// extension, or empty. Any other extension is refused here.
String _requestedMasterExtension(String filePath) {
  final requested = p.extension(filePath).toLowerCase();
  const accepted = {'', '.png', '.fits', '.fit', '.fts'};
  if (!accepted.contains(requested)) {
    throw LiveStackingMasterFormatUnsupported(
      requested,
      reason:
          'the live stacker writes a FITS master of the integration or a '
          'PNG of the render, and nothing else',
    );
  }
  return requested;
}

/// Write the render of [stack]'s current result to [filePath] as PNG: 16-bit
/// linear for mono, the stretched RGBA for color.
Future<LiveStackingMasterSave> _saveRender(
  LiveStackingService stack,
  LoggingService logger,
  String filePath, {
  String? filterKey,
}) async {
  final result = await stack.getCurrentResult(filterKey: filterKey);
  if (result.stats.stackedFrameCount <= 0 ||
      result.width <= 0 ||
      result.height <= 0) {
    throw StateError('There is no stacked master to save yet.');
  }

  final target = p.setExtension(p.withoutExtension(filePath), '.png');
  logger.info(
    'Saving stacked master (${result.stats.stackedFrameCount} frames) to '
    '$target',
    source: 'LiveStackingService',
  );

  if (result.channels == 3) {
    final stretched = await stretchStackPreviewAsync(
      width: result.width,
      height: result.height,
      data: result.data,
      channels: 3,
      maxDimension: 0,
    );
    await bridge.apiSaveRgbaPngFile(
      filePath: target,
      width: stretched.width,
      height: stretched.height,
      rgba: stretched.rgba,
    );
    return LiveStackingMasterSave(
      filePath: target,
      stackedFrameCount: result.stats.stackedFrameCount,
      format: LiveStackingMasterFormat.stretchedColor8,
    );
  }

  await bridge.apiSavePngFile(
    filePath: target,
    width: result.width,
    height: result.height,
    data: result.data,
  );
  return LiveStackingMasterSave(
    filePath: target,
    stackedFrameCount: result.stats.stackedFrameCount,
    format: LiveStackingMasterFormat.linearMono16,
  );
}

/// The kind the engine left a frame out by, read from an add-frame failure:
/// the native refusal, or the [LiveStackingFrameRejected] it was counted as.
LiveStackRefusal? liveStackRefusalOf(Object error) => switch (error) {
  LiveStackingFrameRejected(:final refusal) => refusal,
  bridge.SkotiqError(:final kind, :final message) => switch (kind) {
    bridge.ErrorKind.liveStackMisaligned => LiveStackRefusal(
      LiveStackRefusalKind.misaligned,
      message,
    ),
    bridge.ErrorKind.liveStackOtherFilter => LiveStackRefusal(
      LiveStackRefusalKind.otherFilter,
      message,
    ),
    bridge.ErrorKind.liveStackUnreadable => LiveStackRefusal(
      LiveStackRefusalKind.unreadable,
      message,
    ),
    _ => null,
  },
  _ => null,
};

/// The refusal of a reference frame with too few stars, when [error] is
/// one.
LiveStackReferenceRefusal? liveStackReferenceRefusalOf(Object error) =>
    switch (error) {
      bridge.SkotiqError(
        kind: bridge.ErrorKind.liveStackTooFewReferenceStars,
        :final message,
      ) =>
        LiveStackReferenceRefusal.fromMessage(message),
      _ => null,
    };
