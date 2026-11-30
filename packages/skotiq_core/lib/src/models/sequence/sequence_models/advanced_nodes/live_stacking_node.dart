// ignore_for_file: invalid_annotation_target

part of '../../sequence_models.dart';

/// Operating mode for a [LiveStackingNode].
///
/// `broadcastOnly` keeps the building stack in memory only. The
/// captured FITS files are untouched; the broadcast simply pulls a
/// rendered JPEG of the current stack on demand.
///
/// `recordAndBroadcast` additionally writes the stacked JPEG to the
/// session's save directory after every accepted frame so the user
/// keeps a build-up timelapse alongside the raw subs.
enum LiveStackingMode {
  broadcastOnly,
  recordAndBroadcast;

  String get storageKey => switch (this) {
    LiveStackingMode.broadcastOnly => 'broadcast_only',
    LiveStackingMode.recordAndBroadcast => 'record_and_broadcast',
  };

  String get label => switch (this) {
    LiveStackingMode.broadcastOnly => 'Broadcast only',
    LiveStackingMode.recordAndBroadcast => 'Record + broadcast',
  };

  static LiveStackingMode fromStorageKey(String? key) => switch (key) {
    'record_and_broadcast' => LiveStackingMode.recordAndBroadcast,
    _ => LiveStackingMode.broadcastOnly,
  };
}

/// Stack-combine method for the live stack.
///
/// Wire form is snake_case to match the Rust `StackMethod` enum (see
/// `native/skotiq_native/sequencer/src/node/instructions/live_stacking/wire.rs`).
enum LiveStackingMethod {
  average,
  medianRej,
  sigma;

  String get storageKey => switch (this) {
    LiveStackingMethod.average => 'average',
    LiveStackingMethod.medianRej => 'median_rej',
    LiveStackingMethod.sigma => 'sigma',
  };

  String get label => switch (this) {
    LiveStackingMethod.average => 'Average',
    LiveStackingMethod.medianRej => 'Median + Rejection',
    LiveStackingMethod.sigma => 'Sigma-clipped',
  };

  static LiveStackingMethod fromStorageKey(String? key) => switch (key) {
    'median_rej' => LiveStackingMethod.medianRej,
    'sigma' => LiveStackingMethod.sigma,
    _ => LiveStackingMethod.average,
  };
}

/// EAA / outreach broadcast node.
///
/// When entered, the node arms the broadcast service (a Rust singleton
/// shared with the Dart `BroadcastService`) and immediately returns
/// success. Sibling exposure nodes inside the same `Loop` / target
/// subtree continue to capture frames; each `FrameAccepted` event on
/// the backend feeds the saved FITS into the live-stacking engine and
/// publishes the result as a JPEG on the broadcast endpoint.
///
/// The instruction itself is non-blocking — a user dropping this node
/// in front of an `ExposureNode` does not have to wait on it. Stopping
/// the sequence (or starting a new one) automatically deactivates the
/// broadcast, so a paused public outreach run cannot leak imagery into
/// the next session.
class LiveStackingNode extends SequenceNode {
  /// Operating mode: broadcast only, or also write JPEG snapshots to
  /// disk for a built-up "timelapse" record.
  final LiveStackingMode mode;

  /// Stack-combine method (average / median+rej / sigma-clipped).
  final LiveStackingMethod stackMethod;

  /// Hard cap on number of frames added to the stack. `0` = unlimited.
  /// Long public events should set this so memory does not unbounded-
  /// grow over a multi-hour outreach session.
  final int maxFramesToStack;

  /// Whether the broadcast endpoint serves requests. Off => stack
  /// builds in memory but `/api/broadcast/live-stack` returns 404.
  final bool broadcastEnabled;

  /// Optional shared secret. When set (non-empty), every broadcast
  /// endpoint requires `?token=…` matching this value. `null` (or
  /// empty) = public access — appropriate for outreach but the
  /// settings UI defaults to private to make public an explicit
  /// opt-in.
  final String? authToken;

  /// Optional watermark text rendered on the broadcast JPEG. Variable
  /// interpolation is applied at render time so the user can
  /// write templates like `"M42 — L ${integration.hms}"`. `null`
  /// disables the watermark.
  final String? watermarkText;

  /// Output thumbnail width × height for the broadcast JPEG.
  /// Default 1280 × 720 keeps the payload phone-friendly while
  /// preserving enough detail for the EAA viewer.
  final int thumbnailWidth;
  final int thumbnailHeight;

  LiveStackingNode({
    super.id,
    super.name = 'Live Stacking',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.mode = LiveStackingMode.broadcastOnly,
    this.stackMethod = LiveStackingMethod.average,
    this.maxFramesToStack = 0,
    this.broadcastEnabled = true,
    this.authToken,
    this.watermarkText,
    this.thumbnailWidth = 1280,
    this.thumbnailHeight = 720,
  });

  /// True when no auth token is set, so anyone who can reach the broadcast
  /// page can watch it.
  bool get isPublic => authToken == null || authToken!.isEmpty;

  /// True when a watermark template is configured.
  bool get hasWatermark =>
      watermarkText != null && watermarkText!.trim().isNotEmpty;

  @override
  NodeKind<LiveStackingNode> get kind => NodeKinds.liveStacking;

  @override
  LiveStackingNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    LiveStackingMode? mode,
    LiveStackingMethod? stackMethod,
    int? maxFramesToStack,
    bool? broadcastEnabled,
    // Plain `?? this.X` for authToken and watermarkText. To clear back to
    // null (e.g. flipping a stream from private to public, or removing the
    // watermark) pass `clearAuthToken: true` / `clearWatermarkText: true`,
    // which win over the corresponding value arg and null the field.
    String? authToken,
    String? watermarkText,
    bool clearAuthToken = false,
    bool clearWatermarkText = false,
    int? thumbnailWidth,
    int? thumbnailHeight,
  }) {
    return LiveStackingNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      mode: mode ?? this.mode,
      stackMethod: stackMethod ?? this.stackMethod,
      maxFramesToStack: maxFramesToStack ?? this.maxFramesToStack,
      broadcastEnabled: broadcastEnabled ?? this.broadcastEnabled,
      authToken: clearAuthToken ? null : (authToken ?? this.authToken),
      watermarkText: clearWatermarkText
          ? null
          : (watermarkText ?? this.watermarkText),
      thumbnailWidth: thumbnailWidth ?? this.thumbnailWidth,
      thumbnailHeight: thumbnailHeight ?? this.thumbnailHeight,
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    mode,
    stackMethod,
    maxFramesToStack,
    broadcastEnabled,
    authToken,
    watermarkText,
    thumbnailWidth,
    thumbnailHeight,
  ];
}

/// Parse a duration string of the form "4h 30m", "90m", "3600s", "1.5h"
/// into seconds. Returns null for unparseable input. Used by the
/// integration-budget input on the SmartExposure properties editor.
///
/// Supported units (case-insensitive, may follow a number with or without
/// space): `s` (seconds), `m` (minutes), `h` (hours), `d` (days).
/// Multiple terms are summed: "1h 30m" → 5400. A bare number (no unit) is
/// interpreted as seconds for backwards compatibility with raw entry.
double? parseHumanDurationSecs(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return null;

  // Bare number → seconds.
  final asNumber = double.tryParse(trimmed);
  if (asNumber != null) return asNumber;

  // Token scan: alternating (number, unit) pairs. Whitespace optional.
  final pattern = RegExp(r'(\d+(?:\.\d+)?)\s*([smhdSMHD])');
  final matches = pattern.allMatches(trimmed);
  if (matches.isEmpty) return null;

  double total = 0.0;
  for (final m in matches) {
    final value = double.tryParse(m.group(1) ?? '');
    final unit = m.group(2)?.toLowerCase();
    if (value == null || unit == null) return null;
    switch (unit) {
      case 's':
        total += value;
        break;
      case 'm':
        total += value * 60.0;
        break;
      case 'h':
        total += value * 3600.0;
        break;
      case 'd':
        total += value * 86400.0;
        break;
    }
  }
  return total;
}

final _stackMode = NodeField<LiveStackingNode, LiveStackingMode>(
  'mode',
  (n) => n.mode,
  FieldCodec.custom(
    encode: (mode, store) => mode.storageKey,
    decode: (raw, store) => LiveStackingMode.fromStorageKey(raw as String?),
  ),
);

final _stackMethod = NodeField<LiveStackingNode, LiveStackingMethod>(
  'stackMethod',
  (n) => n.stackMethod,
  FieldCodec.custom(
    encode: (method, store) => method.storageKey,
    decode: (raw, store) => LiveStackingMethod.fromStorageKey(raw as String?),
  ),
);

final _stackMaxFrames = NodeField<LiveStackingNode, int>(
  'maxFramesToStack',
  (n) => n.maxFramesToStack,
  FieldCodec.integer,
);

final _stackBroadcast = NodeField<LiveStackingNode, bool>(
  'broadcastEnabled',
  (n) => n.broadcastEnabled,
  FieldCodec.flag,
);

final _stackToken = NodeField<LiveStackingNode, String?>(
  'authToken',
  (n) => n.authToken,
  FieldCodec.optionalText,
);

final _stackWatermark = NodeField<LiveStackingNode, String?>(
  'watermarkText',
  (n) => n.watermarkText,
  FieldCodec.optionalText,
);

final _stackThumbWidth = NodeField<LiveStackingNode, int>(
  'thumbnailWidth',
  (n) => n.thumbnailWidth,
  FieldCodec.integer,
);

final _stackThumbHeight = NodeField<LiveStackingNode, int>(
  'thumbnailHeight',
  (n) => n.thumbnailHeight,
  FieldCodec.integer,
);

final _liveStackingKind = NodeKind<LiveStackingNode>(
  wireName: 'LiveStacking',
  legacyNames: const ['liveStacking', 'live_stacking'],
  icon: 'cast_connected',
  category: NodeCategory.instruction,
  timed: false,
  create: LiveStackingNode.new,
  fields: [
    _stackMode,
    _stackMethod,
    _stackMaxFrames,
    _stackBroadcast,
    _stackToken,
    _stackWatermark,
    _stackThumbWidth,
    _stackThumbHeight,
  ],
  build: (v) => LiveStackingNode(
    mode: v(_stackMode),
    stackMethod: v(_stackMethod),
    maxFramesToStack: v(_stackMaxFrames),
    broadcastEnabled: v(_stackBroadcast),
    authToken: v(_stackToken),
    watermarkText: v(_stackWatermark),
    thumbnailWidth: v(_stackThumbWidth),
    thumbnailHeight: v(_stackThumbHeight),
  ),
  describe: (n) {
    final access = n.isPublic ? 'public' : 'private';
    return 'Live stacking ($access)';
  },
  diff: [
    NodeDiffLine.of(_stackMode, 'Mode', (v) => v.label),
    NodeDiffLine.of(_stackMethod, 'Stack method', (v) => v.label),
    NodeDiffLine.of(_stackBroadcast, 'Broadcast enabled'),
    NodeDiffLine.summary('Public access', (n) => '${n.isPublic}'),
    NodeDiffLine.of(_stackWatermark, 'Watermark', _orNone),
  ],
);
