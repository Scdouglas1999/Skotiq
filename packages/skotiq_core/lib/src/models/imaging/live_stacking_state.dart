import 'dart:typed_data';

import 'package:skotiq_astro/filters.dart';
import 'package:skotiq_remote_protocol/wire_models.dart'
    show LiveStackConfigWire;

import 'live_stacking_models.dart';

/// Live-stack filter keys in filter order ([compareFilterNames]), the stack
/// of unfiltered frames last.
int compareLiveStackFilters(String a, String b) {
  final aUnfiltered = a == kDefaultLiveStackFilterKey;
  final bUnfiltered = b == kDefaultLiveStackFilterKey;
  if (aUnfiltered != bUnfiltered) return aUnfiltered ? 1 : -1;
  return compareFilterNames(a, b);
}

/// Current state of the live stacking session.
enum LiveStackingStatus {
  /// No stacking session is active.
  idle,

  /// Stacking is active and processing frames.
  running,

  /// An error occurred during stacking.
  error,
}

/// Snapshot of one per-filter live stack slot.
class FilterStackSnapshot {
  final String filterKey;
  final LiveStackingStats stats;
  final Uint16List? previewData;
  final int previewWidth;
  final int previewHeight;
  final int originX;
  final int originY;
  final int referenceWidth;
  final int referenceHeight;
  final int channels;

  /// Stack pixels per [previewData] pixel along each side: 1 for the stack at
  /// full resolution, more for a linked host's binned preview. [previewWidth]
  /// and [previewHeight] are of [previewData]; the origin and reference size
  /// are in stack pixels.
  final int previewBinning;

  final int lastFrameSigmaRejectedPixels;
  final int lastFrameTotalPixels;
  final String? referenceImagePath;
  final int revision;

  /// Latest revision announced by a linked host, even for an unviewed slot.
  /// [revision] describes this client's downloaded pixels.
  final int? hostRevision;
  final List<LiveStackFrameEvent> events;

  /// Frames the feeder's quality gates (HFR, star count) kept from this
  /// stack before the stacker saw them.
  final int skippedFrames;

  /// Why the latest frame left out of this stack was left out, in the words
  /// the frame log shows; null when none was. [stats] carries it too, so it
  /// reaches whatever reads the stats, a linked client included.
  final String? lastRejectReason;

  /// When that frame was left out, in UTC.
  final DateTime? lastRejectedAt;

  /// Frames in the stack, the reference included.
  int get stackedFrames => stats.stackedFrameCount;

  /// Frames this stack was given and left out: refused by the stacker
  /// ([LiveStackingStats.refusedFrameCount]) or skipped by a gate.
  int get rejectedFrames => stats.refusedFrameCount + skippedFrames;

  /// Every frame this stack was given: [stackedFrames] + [rejectedFrames],
  /// the "of 14" in "8 of 14 stacked".
  int get offeredFrames => stackedFrames + rejectedFrames;

  FilterStackSnapshot({
    required this.filterKey,
    LiveStackingStats stats = const LiveStackingStats(),
    this.previewData,
    this.previewWidth = 0,
    this.previewHeight = 0,
    this.originX = 0,
    this.originY = 0,
    int? referenceWidth,
    int? referenceHeight,
    this.channels = 1,
    this.previewBinning = 1,
    this.lastFrameSigmaRejectedPixels = 0,
    this.lastFrameTotalPixels = 0,
    this.referenceImagePath,
    this.revision = 0,
    this.hostRevision,
    this.events = const [],
    this.skippedFrames = 0,
    this.lastRejectReason,
    DateTime? lastRejectedAt,
  }) : lastRejectedAt = lastRejectReason == null ? null : lastRejectedAt,
       stats = stats.withLastReject(
         lastRejectReason,
         lastRejectReason == null ? null : lastRejectedAt,
       ),
       referenceWidth = referenceWidth ?? previewWidth,
       referenceHeight = referenceHeight ?? previewHeight;

  bool get hasPixels =>
      previewData != null && previewWidth > 0 && previewHeight > 0;

  /// The width and height [previewData] covers, in stack pixels. A binned
  /// preview's last column and row may stand for fewer stack pixels than the
  /// factor, so the extent stops at the reference frame's edge.
  int get previewStackWidth =>
      _stackExtent(previewWidth, originX, referenceWidth);
  int get previewStackHeight =>
      _stackExtent(previewHeight, originY, referenceHeight);

  int _stackExtent(int preview, int origin, int reference) {
    final binned = preview * previewBinning;
    if (previewBinning <= 1 || reference <= origin) return binned;
    return binned < reference - origin ? binned : reference - origin;
  }

  double get lastFrameSigmaRejectionRate {
    if (lastFrameTotalPixels <= 0) return 0.0;
    return lastFrameSigmaRejectedPixels / lastFrameTotalPixels;
  }

  double get totalIntegrationSecs => stats.totalIntegrationSecs;

  FilterStackSnapshot copyWith({
    LiveStackingStats? stats,
    Uint16List? previewData,
    bool clearPreviewData = false,
    int? previewWidth,
    int? previewHeight,
    int? originX,
    int? originY,
    int? referenceWidth,
    int? referenceHeight,
    int? channels,
    int? previewBinning,
    int? lastFrameSigmaRejectedPixels,
    int? lastFrameTotalPixels,
    String? referenceImagePath,
    bool clearReferenceImagePath = false,
    int? revision,
    int? hostRevision,
    List<LiveStackFrameEvent>? events,
    int? skippedFrames,
    String? lastRejectReason,
    DateTime? lastRejectedAt,
    bool clearLastRejectReason = false,
  }) {
    return FilterStackSnapshot(
      filterKey: filterKey,
      stats: stats ?? this.stats,
      previewData: clearPreviewData ? null : (previewData ?? this.previewData),
      previewWidth: previewWidth ?? this.previewWidth,
      previewHeight: previewHeight ?? this.previewHeight,
      originX: originX ?? this.originX,
      originY: originY ?? this.originY,
      referenceWidth: referenceWidth ?? this.referenceWidth,
      referenceHeight: referenceHeight ?? this.referenceHeight,
      channels: channels ?? this.channels,
      previewBinning: previewBinning ?? this.previewBinning,
      lastFrameSigmaRejectedPixels:
          lastFrameSigmaRejectedPixels ?? this.lastFrameSigmaRejectedPixels,
      lastFrameTotalPixels: lastFrameTotalPixels ?? this.lastFrameTotalPixels,
      referenceImagePath: clearReferenceImagePath
          ? null
          : (referenceImagePath ?? this.referenceImagePath),
      revision: revision ?? this.revision,
      hostRevision: hostRevision ?? this.hostRevision,
      events: events ?? this.events,
      skippedFrames: skippedFrames ?? this.skippedFrames,
      lastRejectReason: clearLastRejectReason
          ? null
          : (lastRejectReason ?? this.lastRejectReason),
      lastRejectedAt: clearLastRejectReason
          ? null
          : (lastRejectReason != null ? lastRejectedAt : this.lastRejectedAt),
    );
  }
}

/// Full state of the live stacking session for UI consumption.
class LiveStackingState {
  final LiveStackingStatus status;
  final LiveStackingStats stats;
  final LiveStackingConfig config;

  /// True when live stacking is armed to automatically capture and stack
  /// incoming frames (even before the first frame arrives to create a filter
  /// slot).
  final bool isArmed;

  /// Active per-filter live stacks keyed by normalized filter name (`L`, `Ha`,
  /// `OIII`, `Unfiltered`, ...).
  final Map<String, FilterStackSnapshot> filterStacks;

  /// The filter stack currently selected for preview, statistics, and Darkroom
  /// processing.
  final String? selectedFilterKey;

  /// Chronological (newest-first) log of evaluated frames across all filters.
  final List<LiveStackFrameEvent> frameLog;

  /// The most recent stacked preview image as u16 pixel data (mirrors the
  /// selected filter stack for backward compatibility with all existing viewers).
  final Uint16List? previewData;
  final int previewWidth;
  final int previewHeight;

  /// Sigma-clip pixels rejected on the most recently added frame.
  ///
  /// Derived from the cumulative total reported by Rust on each frame add:
  /// `stats.totalSigmaRejectedPixels - previous_total`. A spike in this value
  /// indicates a problem with the latest frame (clouds, satellite trail,
  /// drift, etc.) and is surfaced loudly in the UI.
  final int lastFrameSigmaRejectedPixels;

  /// Total pixel count of the most recently added frame. Captured from the
  /// stacker's output dimensions so the UI can compute a rejection rate
  /// (`lastFrameSigmaRejectedPixels / lastFrameTotalPixels`) without
  /// reaching back into [previewWidth]/[previewHeight] (which may be
  /// updated independently when a fresh preview is rendered).
  final int lastFrameTotalPixels;

  /// Error message if status == error.
  final String? errorMessage;

  /// On-disk path of the frame this stack is aligned to, when the session was
  /// started from a file.
  ///
  /// Every subsequent frame is registered onto this one, so the stack's pixel
  /// geometry IS this sub's — which is what lets a consumer resolve the
  /// stack's WCS, scale and orientation from the reference's own header
  /// instead of guessing them. Null when the stack was started from raw pixel
  /// data, when a remote host was armed without naming a reference, and
  /// whenever no stack is running.
  final String? referenceImagePath;

  const LiveStackingState({
    this.status = LiveStackingStatus.idle,
    this.stats = const LiveStackingStats(),
    this.config = const LiveStackingConfig(),
    this.isArmed = false,
    this.filterStacks = const {},
    this.selectedFilterKey,
    this.frameLog = const [],
    this.previewData,
    this.previewWidth = 0,
    this.previewHeight = 0,
    this.lastFrameSigmaRejectedPixels = 0,
    this.lastFrameTotalPixels = 0,
    this.errorMessage,
    this.referenceImagePath,
  });

  /// Sorted list of filter keys currently holding live stacks.
  List<String> get availableFilters {
    if (filterStacks.isEmpty) return const [];
    final keys = filterStacks.keys.toList(growable: false)
      ..sort(compareLiveStackFilters);
    return keys;
  }

  /// The running filter stack [filter] names by the filter-name rule
  /// ([matchingFilterIndex]), so `H-alpha` names the `Ha` stack; null when
  /// there is none.
  String? slotNamed(String filter) {
    final keys = filterStacks.keys.toList(growable: false);
    final index = matchingFilterIndex(filter, keys);
    return index == null ? null : keys[index];
  }

  /// Currently selected filter stack snapshot, or null when none exist.
  FilterStackSnapshot? get activeFilterStack {
    if (filterStacks.isEmpty) return null;
    if (selectedFilterKey != null &&
        filterStacks.containsKey(selectedFilterKey)) {
      return filterStacks[selectedFilterKey];
    }
    return filterStacks[availableFilters.first];
  }

  /// The width and height the preview covers, in stack pixels
  /// ([FilterStackSnapshot.previewStackWidth]).
  int get previewStackWidth =>
      activeFilterStack?.previewStackWidth ?? previewWidth;
  int get previewStackHeight =>
      activeFilterStack?.previewStackHeight ?? previewHeight;

  /// The filter the live stack views show and act on: the selected one, else
  /// the first slot, else the unfiltered stack.
  String get viewedFilterKey =>
      selectedFilterKey ??
      activeFilterStack?.filterKey ??
      kDefaultLiveStackFilterKey;

  /// True when live stacking is running or armed for incoming frames.
  bool get isActiveOrArmed => status == LiveStackingStatus.running || isArmed;

  /// True when at least one stack has accumulated frames.
  bool get hasStackedFrames =>
      totalFramesAcrossFilters > 0 || stats.stackedFrameCount > 0;

  /// Total stacked frames across all active filter slots.
  int get totalFramesAcrossFilters {
    if (filterStacks.isEmpty) return stats.stackedFrameCount;
    var total = 0;
    for (final s in filterStacks.values) {
      total += s.stats.stackedFrameCount;
    }
    return total;
  }

  /// Total integration seconds across all active filter slots.
  double get totalIntegrationAcrossFilters {
    if (filterStacks.isEmpty) return stats.totalIntegrationSecs;
    var total = 0.0;
    for (final s in filterStacks.values) {
      total += s.stats.totalIntegrationSecs;
    }
    return total;
  }

  /// Per-frame sigma rejection rate (0.0 .. 1.0). Returns 0 when no frame
  /// has been processed yet to avoid divide-by-zero.
  double get lastFrameSigmaRejectionRate {
    if (lastFrameTotalPixels <= 0) return 0.0;
    return lastFrameSigmaRejectedPixels / lastFrameTotalPixels;
  }

  LiveStackingState copyWith({
    LiveStackingStatus? status,
    LiveStackingStats? stats,
    LiveStackingConfig? config,
    bool? isArmed,
    Map<String, FilterStackSnapshot>? filterStacks,
    String? selectedFilterKey,
    bool clearSelectedFilterKey = false,
    List<LiveStackFrameEvent>? frameLog,
    Uint16List? previewData,
    bool clearPreviewData = false,
    int? previewWidth,
    int? previewHeight,
    int? lastFrameSigmaRejectedPixels,
    int? lastFrameTotalPixels,
    String? errorMessage,
    bool clearErrorMessage = false,
    String? referenceImagePath,
    bool clearReferenceImagePath = false,
  }) {
    return LiveStackingState(
      status: status ?? this.status,
      stats: stats ?? this.stats,
      config: config ?? this.config,
      isArmed: isArmed ?? this.isArmed,
      filterStacks: filterStacks ?? this.filterStacks,
      selectedFilterKey: clearSelectedFilterKey
          ? null
          : (selectedFilterKey ?? this.selectedFilterKey),
      frameLog: frameLog ?? this.frameLog,
      previewData: clearPreviewData ? null : (previewData ?? this.previewData),
      previewWidth: previewWidth ?? this.previewWidth,
      previewHeight: previewHeight ?? this.previewHeight,
      lastFrameSigmaRejectedPixels:
          lastFrameSigmaRejectedPixels ?? this.lastFrameSigmaRejectedPixels,
      lastFrameTotalPixels: lastFrameTotalPixels ?? this.lastFrameTotalPixels,
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
      referenceImagePath: clearReferenceImagePath
          ? null
          : (referenceImagePath ?? this.referenceImagePath),
    );
  }
}

/// One filter slot of a host's live stack, without its pixels.
class LiveStackSlotSummary {
  const LiveStackSlotSummary({
    required this.filterKey,
    required this.stats,
    required this.width,
    required this.height,
    this.originX = 0,
    this.originY = 0,
    int? referenceWidth,
    int? referenceHeight,
    required this.channels,
    required this.revision,
    this.skippedFrames = 0,
  }) : referenceWidth = referenceWidth ?? width,
       referenceHeight = referenceHeight ?? height;

  final String filterKey;
  final LiveStackingStats stats;

  /// [FilterStackSnapshot.skippedFrames] on the host.
  final int skippedFrames;

  /// [FilterStackSnapshot.rejectedFrames] on the host.
  int get rejectedFrames => stats.refusedFrameCount + skippedFrames;
  final int width;
  final int height;
  final int originX;
  final int originY;
  final int referenceWidth;
  final int referenceHeight;
  final int channels;

  /// Changes whenever the slot's pixels do.
  final int revision;

  Map<String, Object?> toJson() => {
    'filterKey': filterKey,
    'stats': stats.toJson(),
    'width': width,
    'height': height,
    'originX': originX,
    'originY': originY,
    'referenceWidth': referenceWidth,
    'referenceHeight': referenceHeight,
    'channels': channels,
    'revision': revision,
    'skippedFrames': skippedFrames,
  };

  /// Throws [FormatException] for a slot without its key, stats or counts.
  factory LiveStackSlotSummary.fromJson(Map<String, dynamic> json) {
    int count(String key) {
      final value = json[key];
      if (value is num) return value.toInt();
      throw FormatException('Live stack slot has no integer "$key"');
    }

    final key = json['filterKey'];
    final stats = json['stats'];
    if (key is! String || stats is! Map<String, dynamic>) {
      throw const FormatException('Live stack slot has no filter key or stats');
    }
    return LiveStackSlotSummary(
      filterKey: key,
      stats: LiveStackingStats.fromJson(stats),
      width: count('width'),
      height: count('height'),
      originX: json.containsKey('originX') ? count('originX') : 0,
      originY: json.containsKey('originY') ? count('originY') : 0,
      referenceWidth: json.containsKey('referenceWidth')
          ? count('referenceWidth')
          : count('width'),
      referenceHeight: json.containsKey('referenceHeight')
          ? count('referenceHeight')
          : count('height'),
      channels: count('channels'),
      revision: count('revision'),
      skippedFrames: switch (json['skippedFrames']) {
        final int skipped when skipped > 0 => skipped,
        _ => 0,
      },
    );
  }
}

/// A host's running live stack as its runtime channel shares it: whether it
/// waits for frames and what each filter slot holds. Pixels are fetched per
/// slot over the stacking routes.
class LiveStackSummary {
  const LiveStackSummary({
    required this.armed,
    required this.slots,
    required this.config,
  });

  /// Null when no stack is running, including one whose start failed.
  static LiveStackSummary? of(LiveStackingState state) {
    if (state.status != LiveStackingStatus.running) return null;
    return LiveStackSummary(
      armed: state.isArmed,
      config: state.config,
      slots: [
        for (final key in state.availableFilters)
          if (state.filterStacks[key] case final slot?)
            LiveStackSlotSummary(
              filterKey: key,
              stats: slot.stats,
              width: slot.previewWidth,
              height: slot.previewHeight,
              originX: slot.originX,
              originY: slot.originY,
              referenceWidth: slot.referenceWidth,
              referenceHeight: slot.referenceHeight,
              channels: slot.channels,
              revision: slot.revision,
              skippedFrames: slot.skippedFrames,
            ),
      ],
    );
  }

  final bool armed;
  final List<LiveStackSlotSummary> slots;

  /// The settings the host stacks with, which a linked client shows in place
  /// of its own.
  final LiveStackingConfig config;

  Map<String, Object?> toJson() => {
    'armed': armed,
    'slots': [for (final slot in slots) slot.toJson()],
    'config': config.toWireJson(),
  };

  /// Throws [FormatException] for a value the two ends disagree about.
  factory LiveStackSummary.fromJson(Map<String, dynamic> json) {
    final armed = json['armed'];
    final slots = json['slots'];
    final config = json['config'];
    if (armed is! bool || slots is! List || config is! Map<String, dynamic>) {
      throw const FormatException('Live stack summary is incomplete');
    }
    return LiveStackSummary(
      armed: armed,
      config: LiveStackingConfig.fromWire(LiveStackConfigWire.fromJson(config)),
      slots: [
        for (final slot in slots)
          if (slot is Map<String, dynamic>)
            LiveStackSlotSummary.fromJson(slot)
          else
            throw const FormatException('Live stack slot is not an object'),
      ],
    );
  }
}
