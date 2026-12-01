import 'package:skotiq_astro/format.dart';
import 'dart:async';
import 'dart:math' as math;

import '../models/backend/device_capabilities.dart';
import '../models/sequence/sequence_models.dart';
import 'disk_space_service.dart';
import '../utils/logging_service.dart';
import '../models/disk_space.dart';

/// Default thresholds for disk-space watchdog.
///
/// Picked so a typical multi-hour DSLR/CMOS run can be paused with a few frames
/// of headroom before the OS itself complains:
/// - Warning at 10 GB free: enough for ~100-200 standard frames at 50-100 MB.
/// - Abort at 2 GB free: leaves room for the OS swap/log files to breathe
///   and for the sequencer to finish writing the in-flight frame cleanly.
const int kDefaultDiskWarningGb = 10;
const int kDefaultDiskAbortGb = 2;

/// Pre-flight severity returned by [DiskSpaceProjection].
///
/// `blocking` should hard-stop the sequence; `warning` should require an
/// explicit user override; `info` is informational only.
enum DiskSpaceSeverity { info, warning, blocking }

/// Pre-flight result for a sequence: free space vs. projected size.
///
/// Computed by [DiskSpaceGuardService.projectSequence]; mirrors the three
/// severity bands described in the F3 spec:
/// - info     if projected < 60% of free
/// - warning  if projected > 60% of free
/// - blocking if projected > free - 2 GB safety margin
class DiskSpaceProjection {
  final int freeBytes;
  final int totalBytes;
  final int projectedBytes;
  final DiskSpaceSeverity severity;
  final String headline;
  final String detail;

  const DiskSpaceProjection({
    required this.freeBytes,
    required this.totalBytes,
    required this.projectedBytes,
    required this.severity,
    required this.headline,
    required this.detail,
  });

  int get bytesAfterRun => freeBytes - projectedBytes;
}

/// Live watchdog event emitted while a session is running.
class DiskSpaceWatchdogEvent {
  final DiskSpaceInfo snapshot;
  final DiskSpaceSeverity severity;
  final String message;

  const DiskSpaceWatchdogEvent({
    required this.snapshot,
    required this.severity,
    required this.message,
  });
}

/// 2 GB hard safety margin: writes that overrun this leave the OS without
/// scratch space for journals, swap, and log rotation — and in practice
/// any further capture will fail mid-frame. Used by both the pre-flight
/// projection and the mid-run abort threshold.
const int kSafetyMarginBytes = 2 * 1024 * 1024 * 1024;

/// Cooperative service that combines [DiskSpaceService] queries with
/// projection math and a periodic watchdog.
///
/// The watchdog is implemented purely in Dart: no FRB churn, and the
/// Rust sequencer keeps a single source of truth for the run. Watching from
/// the Dart side is enough — the executor's stop()/pause() path is exposed
/// in Dart and reaches the native runtime through the existing backend.
class DiskSpaceGuardService {
  final DiskSpaceService _diskService;
  final LoggingService? _logger;

  Timer? _watchdogTimer;
  StreamController<DiskSpaceWatchdogEvent>? _eventsController;
  bool _hasEmittedWarning = false;
  bool _hasEmittedAbort = false;
  bool _watchdogPollInFlight = false;
  int _watchdogGeneration = 0;

  DiskSpaceGuardService({
    required DiskSpaceService diskService,
    LoggingService? logger,
  }) : _diskService = diskService,
       _logger = logger;

  /// Compute the per-frame byte cost for an [ExposureNode] given camera
  /// [capabilities]. Returns null when capabilities are missing (caller
  /// should treat that as "cannot project; warn the user").
  ///
  /// Sizing model:
  ///   bytes_per_frame = (width / binX) * (height / binY) * bytes_per_pixel
  ///   bytes_per_pixel = ceil(bit_depth / 8) * channels
  ///
  /// Channels: mono = 1; one-shot-color sensors save the raw Bayer mosaic
  /// (also 1 channel at the sensor level — debayering happens later) so we
  /// treat color cameras the same as mono for storage projection. FITS/XISF
  /// headers add ~40 KB which is rounded into a 64 KB per-frame overhead.
  static int? projectFrameBytes(
    ExposureNode node,
    CameraCapabilities? capabilities,
  ) {
    if (capabilities == null) return null;
    final maxWidth = capabilities.maxWidth;
    final maxHeight = capabilities.maxHeight;
    if (maxWidth <= 0 || maxHeight <= 0) return null;

    final binX = node.binning.xFactor;
    final binY = node.binning.yFactor;
    final width = (maxWidth / binX).floor();
    final height = (maxHeight / binY).floor();
    final bytesPerPixel = ((capabilities.bitDepth + 7) ~/ 8);
    if (bytesPerPixel <= 0) return null;
    // 64 KB header overhead per frame for FITS/XISF metadata.
    return width * height * bytesPerPixel + 65536;
  }

  /// Frame size for one sub at [binning] given [capabilities], or null when
  /// the camera reports no usable geometry.
  static int? _frameBytesAt(
    BinningMode binning,
    CameraCapabilities capabilities,
  ) {
    final maxWidth = capabilities.maxWidth;
    final maxHeight = capabilities.maxHeight;
    if (maxWidth <= 0 || maxHeight <= 0) return null;
    final width = (maxWidth / binning.xFactor).floor();
    final height = (maxHeight / binning.yFactor).floor();
    final bytesPerPixel = ((capabilities.bitDepth + 7) ~/ 8);
    if (bytesPerPixel <= 0) return null;
    return width * height * bytesPerPixel + 65536;
  }

  /// Total projected bytes for every frame the sequence's enabled capture
  /// nodes take, given [capabilities]. Returns null if any capture node lacks
  /// a usable per-frame cost (the caller should treat that as "unknown" and
  /// surface a warning rather than guessing).
  ///
  /// The tree is walked from its roots: a disabled node drops its whole
  /// subtree, a loop multiplies its children by the passes [loopPasses]
  /// gives it, and a Smart Exposure contributes each filter plan's frames at
  /// that plan's binning. A Smart Exposure looping until its target window
  /// closes counts its planned frames. Loops that run until a condition
  /// (time, dark, altitude) count one pass, so the figure is a floor.
  static int? projectSequenceBytes(
    Sequence sequence,
    CameraCapabilities? capabilities,
  ) => _projectBytes(
    sequence,
    capabilities,
    (loop) => math.max(0, loopPasses(loop, sequence.nodes) ?? 1),
  );

  /// [projectSequenceBytes] with an integration-time loop counted as one
  /// pass: a target window, dawn or the night's end may stop the loop before
  /// it reaches its target, so only these bytes may refuse a run.
  static int? _certainSequenceBytes(
    Sequence sequence,
    CameraCapabilities? capabilities,
  ) => _projectBytes(
    sequence,
    capabilities,
    (loop) => loop.conditionType == LoopConditionType.integrationTime
        ? 1
        : math.max(0, loopPasses(loop, sequence.nodes) ?? 1),
  );

  static int? _projectBytes(
    Sequence sequence,
    CameraCapabilities? capabilities,
    int Function(LoopNode loop) passes,
  ) {
    if (capabilities == null) return null;
    final roots = <SequenceNode>[];
    final rootId = sequence.rootNodeId;
    if (rootId != null) {
      final root = sequence.nodes[rootId];
      if (root != null) roots.add(root);
    } else {
      roots.addAll(sequence.nodes.values.where((n) => n.parentId == null));
    }
    final visited = <String>{};
    int? walk(SequenceNode node, int multiplier) {
      if (!node.isEnabled || !visited.add(node.id)) return 0;
      var total = 0;
      if (node is ExposureNode) {
        final perFrame = projectFrameBytes(node, capabilities);
        if (perFrame == null) return null;
        total += perFrame * node.count * multiplier;
      } else if (node is SmartExposureNode) {
        final bytes = _smartExposureBytes(node, capabilities);
        if (bytes == null) return null;
        total += bytes * multiplier;
      }
      final childMultiplier = node is LoopNode
          ? multiplier * passes(node)
          : multiplier;
      for (final childId in node.childIds) {
        final child = sequence.nodes[childId];
        if (child == null) continue;
        final childBytes = walk(child, childMultiplier);
        if (childBytes == null) return null;
        total += childBytes;
      }
      return total;
    }

    var total = 0;
    for (final root in roots) {
      final bytes = walk(root, 1);
      if (bytes == null) return null;
      total += bytes;
    }
    return total;
  }

  static int? _smartExposureBytes(
    SmartExposureNode node,
    CameraCapabilities capabilities,
  ) {
    if (node.plans.isEmpty) return 0;
    if (node.loopUntilStopped && node.integrationBudgetSecs <= 0) {
      // The target window ends it. The planner sizes each plan's count to
      // fill that window, so the planned counts are the night's frames; a
      // node with no planned counts counts one pass.
      final planned = node.plans.fold<int>(0, (sum, p) => sum + p.count);
      var total = 0;
      for (final plan in node.plans) {
        final perFrame = _frameBytesAt(plan.binning, capabilities);
        if (perFrame == null) return null;
        total += perFrame * (planned > 0 ? plan.count : 1);
      }
      return total;
    }
    if (node.loopUntilStopped) {
      // One sub per filter per pass until the budget is met.
      final passSecs = node.plans.fold<double>(
        0,
        (sum, p) => sum + p.durationSecs,
      );
      var passes = 1;
      if (node.integrationBudgetSecs > 0 && passSecs > 0) {
        passes = (node.integrationBudgetSecs / passSecs).ceil();
      }
      var total = 0;
      for (final plan in node.plans) {
        final perFrame = _frameBytesAt(plan.binning, capabilities);
        if (perFrame == null) return null;
        total += perFrame * passes;
      }
      return total;
    }
    var total = 0;
    for (final plan in node.plans) {
      final perFrame = _frameBytesAt(plan.binning, capabilities);
      if (perFrame == null) return null;
      total += perFrame * plan.count;
    }
    return total;
  }

  /// Run the pre-flight projection. Both [capturePath] and [sequence] must
  /// be supplied; [capabilities] is optional but recommended.
  ///
  /// Propagates [DiskSpaceException] when the disk query fails. Callers
  /// should NOT silently catch and substitute zero — surface the error.
  Future<DiskSpaceProjection> projectSequence({
    required String capturePath,
    required Sequence sequence,
    required CameraCapabilities? capabilities,
    DiskSpaceInfo? diskSpace,
  }) async {
    // A supplied sample is the disk. Do not ask the local machine, which on
    // a viewer would be a different volume than the host's capture path.
    final snapshot = diskSpace ?? await _diskService.query(capturePath);
    final projected = projectSequenceBytes(sequence, capabilities);

    if (projected == null) {
      // Camera capability missing: we can't project size but we can still
      // report free space. Mark as info so the user is aware.
      return DiskSpaceProjection(
        freeBytes: snapshot.freeBytes,
        totalBytes: snapshot.totalBytes,
        projectedBytes: 0,
        severity: DiskSpaceSeverity.info,
        headline:
            '${ByteFormat.size(snapshot.freeBytes)} free on ${snapshot.path}; projected size unknown',
        detail:
            'Connect a camera so sequence size can be projected against free space.',
      );
    }

    final free = snapshot.freeBytes;
    final afterRun = free - projected;
    final certain = _certainSequenceBytes(sequence, capabilities)!;

    if (free - certain < kSafetyMarginBytes) {
      return DiskSpaceProjection(
        freeBytes: free,
        totalBytes: snapshot.totalBytes,
        projectedBytes: projected,
        severity: DiskSpaceSeverity.blocking,
        headline:
            'Run cannot complete: would leave only ${ByteFormat.size(afterRun)} free '
            '(${ByteFormat.size(projected)} needed, ${ByteFormat.size(free)} available)',
        detail:
            'The capture directory does not have enough free space to finish '
            'this sequence with a ${ByteFormat.size(kSafetyMarginBytes)} safety '
            'margin. Free up space, choose a '
            'different drive, or shorten the run before starting.',
      );
    }

    if (afterRun < kSafetyMarginBytes) {
      return DiskSpaceProjection(
        freeBytes: free,
        totalBytes: snapshot.totalBytes,
        projectedBytes: projected,
        severity: DiskSpaceSeverity.warning,
        headline:
            'Run may not fit: its integration loops would leave only '
            '${ByteFormat.size(afterRun)} free '
            '(${ByteFormat.size(projected)} needed, ${ByteFormat.size(free)} available)',
        detail:
            'The integration-time loops plan more frames than the capture '
            'directory holds with a ${ByteFormat.size(kSafetyMarginBytes)} '
            'safety margin. A target window or dawn may end them sooner. Free '
            'up space or choose a different drive to be sure.',
      );
    }

    if (projected > free * 0.6) {
      return DiskSpaceProjection(
        freeBytes: free,
        totalBytes: snapshot.totalBytes,
        projectedBytes: projected,
        severity: DiskSpaceSeverity.warning,
        headline:
            'Run will leave ${ByteFormat.size(afterRun)} free '
            '(needs ${ByteFormat.size(projected)} of ${ByteFormat.size(free)} available)',
        detail:
            'This sequence will consume more than 60% of the available space. '
            'Consider archiving recent images before starting.',
      );
    }

    return DiskSpaceProjection(
      freeBytes: free,
      totalBytes: snapshot.totalBytes,
      projectedBytes: projected,
      severity: DiskSpaceSeverity.info,
      headline:
          'You have ${ByteFormat.size(free)} free; this run will consume ~${ByteFormat.size(projected)}',
      detail:
          '${ByteFormat.size(afterRun)} will remain free after the sequence finishes.',
    );
  }

  /// Sample the disk once at a fixed point in time (e.g. for the Storage
  /// tile). Propagates [DiskSpaceException].
  Future<DiskSpaceInfo> sample(String capturePath) =>
      _diskService.query(capturePath);

  bool get isRunning => _watchdogTimer?.isActive == true;

  final List<DiskSpaceWatch> _watches = [];

  /// Polls [capturePath] while the returned watch is held and hands every
  /// event to [onEvent].
  ///
  /// Each new watch restarts the poll at its path with fresh thresholds, so a
  /// watch taken on a disk that is already full hears about it at the first
  /// sample. A watch [forRun] belongs to a run that reacts to the events
  /// itself.
  DiskSpaceWatch watch({
    required String capturePath,
    required void Function(DiskSpaceWatchdogEvent event) onEvent,
    bool forRun = false,
  }) {
    final watch = DiskSpaceWatch._(
      this,
      events.listen(onEvent),
      capturePath,
      forRun,
    );
    _watches.add(watch);
    _pollPath = capturePath;
    start(capturePath: capturePath);
    return watch;
  }

  String? _pollPath;

  /// A run holds a watch and reacts to the events itself.
  bool get runIsWatching => _watches.any((watch) => watch.forRun);

  /// The poll runs while any watch is held, on the path of the newest one.
  void _release(DiskSpaceWatch watch) {
    if (!_watches.remove(watch)) return;
    if (_watches.isEmpty) {
      _pollPath = null;
      stop();
      return;
    }
    final path = _watches.last.capturePath;
    if (path == _pollPath) return;
    _pollPath = path;
    start(capturePath: path);
  }

  /// Stream of watchdog events. Closed when [stop] is called.
  Stream<DiskSpaceWatchdogEvent> get events {
    _eventsController ??= StreamController<DiskSpaceWatchdogEvent>.broadcast();
    return _eventsController!.stream;
  }

  /// Start the watchdog. Polls every [interval] (default 30 s) and emits a
  /// [DiskSpaceWatchdogEvent] when free space drops below either threshold.
  /// Re-arming hysteresis: once a severity has fired, we don't fire the same
  /// severity again until free space recovers above the next threshold. This
  /// keeps the UI from spamming the alert log mid-run.
  void start({
    required String capturePath,
    int warningBytes = kDefaultDiskWarningGb * 1024 * 1024 * 1024,
    int abortBytes = kDefaultDiskAbortGb * 1024 * 1024 * 1024,
    Duration interval = const Duration(seconds: 30),
  }) {
    stop();
    _eventsController ??= StreamController<DiskSpaceWatchdogEvent>.broadcast();
    _hasEmittedWarning = false;
    _hasEmittedAbort = false;
    final generation = _watchdogGeneration;

    Future<void> poll() async {
      if (generation != _watchdogGeneration || _watchdogPollInFlight) return;
      _watchdogPollInFlight = true;
      try {
        final snapshot = await _diskService.query(capturePath);
        if (generation != _watchdogGeneration) return;
        if (snapshot.freeBytes < abortBytes && !_hasEmittedAbort) {
          _hasEmittedAbort = true;
          _emit(
            DiskSpaceWatchdogEvent(
              snapshot: snapshot,
              severity: DiskSpaceSeverity.blocking,
              message:
                  'Critical: only ${ByteFormat.size(snapshot.freeBytes)} free on ${snapshot.path}. '
                  'Pause and free up space before continuing.',
            ),
          );
        } else if (snapshot.freeBytes < warningBytes && !_hasEmittedWarning) {
          _hasEmittedWarning = true;
          _emit(
            DiskSpaceWatchdogEvent(
              snapshot: snapshot,
              severity: DiskSpaceSeverity.warning,
              message:
                  'Low disk space: ${ByteFormat.size(snapshot.freeBytes)} free on ${snapshot.path}. '
                  'Consider stopping after the current target.',
            ),
          );
        }

        // Reset hysteresis if space comes back (e.g. user archived mid-run).
        if (snapshot.freeBytes >= warningBytes * 1.1) {
          _hasEmittedWarning = false;
        }
        if (snapshot.freeBytes >= abortBytes * 2) {
          _hasEmittedAbort = false;
        }
      } catch (e, stack) {
        if (generation != _watchdogGeneration) return;
        _logger?.warning(
          'Disk-space watchdog poll failed: $e\n$stack',
          source: 'DiskSpaceGuardService',
        );
        // We propagate failure as a watchdog event so the UI can show the user
        // that monitoring is degraded. We do NOT silently continue — silent
        // failure here would defeat the whole point of the watchdog.
        _emit(
          DiskSpaceWatchdogEvent(
            snapshot: DiskSpaceInfo(
              path: capturePath,
              totalBytes: 0,
              freeBytes: 0,
              sampledAt: DateTime.now(),
            ),
            severity: DiskSpaceSeverity.warning,
            message: 'Disk-space monitoring failed: $e',
          ),
        );
      } finally {
        if (generation == _watchdogGeneration) {
          _watchdogPollInFlight = false;
        }
      }
    }

    // Run an immediate first poll so the user sees the current state.
    unawaited(poll());
    _watchdogTimer = Timer.periodic(interval, (_) => unawaited(poll()));
  }

  /// Stop the watchdog (if running) and close the event stream.
  void stop() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _watchdogGeneration++;
    _watchdogPollInFlight = false;
  }

  /// Dispose: cancels the timer and closes the event stream. Safe to call
  /// even if [start] was never invoked.
  void dispose() {
    stop();
    _eventsController?.close();
    _eventsController = null;
  }

  void _emit(DiskSpaceWatchdogEvent event) {
    _eventsController?.add(event);
  }
}

/// One holder's interest in the disk-space poll; see
/// [DiskSpaceGuardService.watch].
class DiskSpaceWatch {
  DiskSpaceWatch._(
    this._guard,
    this._subscription,
    this.capturePath,
    this.forRun,
  );

  final DiskSpaceGuardService _guard;
  final StreamSubscription<DiskSpaceWatchdogEvent> _subscription;
  final String capturePath;
  final bool forRun;

  /// Stops listening. Releasing twice does nothing.
  void release() {
    unawaited(_subscription.cancel());
    _guard._release(this);
  }
}

/// Internal helper: BinningMode -> integer factors. Kept here (not on the
/// enum itself) so the model file stays free of behavioural code.
extension _BinningFactors on BinningMode {
  int get xFactor => switch (this) {
    BinningMode.one => 1,
    BinningMode.two => 2,
    BinningMode.three => 3,
    BinningMode.four => 4,
  };
  int get yFactor => xFactor; // No asymmetric binning in the model layer.
}
