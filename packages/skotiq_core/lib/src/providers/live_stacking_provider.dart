import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_remote_protocol/wire_models.dart'
    show JobState, RemoteJob;

import 'async_scope.dart';
import 'clock_provider.dart';
import 'database_provider.dart';
import 'frame_record_updates.dart';
import 'session_provider.dart';
import 'settings_provider.dart'
    show appObserverLocationProvider, appSettingsProvider;
import '../settings/app_settings_state.g.dart' show AppSettingDefs;
import 'sequence/sequence_progress.dart';
import 'sequence/sequence_selection.dart';
import 'sequence/sequence_executor/frame_attribution.dart';
import '../database/database.dart' show DbCapturedImage;
import '../services/live_stack_night.dart';
import '../errors/error_text.dart';
import '../backend/skotiq_backend.dart';
import '../services/live_stacking_service.dart';
import '../utils/logging_service.dart';
import '../utils/poll_pace.dart';
import 'backend_provider.dart';
import 'live_stacking_service_provider.dart';
import 'logging_service_provider.dart';
import '../models/imaging/live_stacking_models.dart';
import '../models/imaging/live_stacking_state.dart';

final _storedFramingProvider = FutureProvider<LiveStackFraming>((ref) async {
  final raw = await ref
      .watch(databaseProvider)
      .settingsDao
      .getSetting(AppSettingDefs.liveStackFraming.key);
  return LiveStackFraming.fromWire(raw) ?? LiveStackFraming.intersection;
});

/// StateNotifier that manages the live stacking session.
///
/// Coordinates the LiveStackingService and exposes state to the UI.
class LiveStackingNotifier extends StateNotifier<LiveStackingState> {
  final Ref _ref;
  bool _framingEdited = false;

  Future<LiveStackingConfig> defaultConfig() async {
    if (state.status != LiveStackingStatus.idle) return state.config;
    final residualHfr = (await _ref.read(
      appSettingsProvider.future,
    )).liveStackMaxAlignmentResidualHfr;
    final framing = _framingEdited
        ? null
        : await _ref.read(_storedFramingProvider.future);
    if (state.status != LiveStackingStatus.idle) return state.config;
    return state.config.copyWith(
      framing: framing,
      maxAlignmentResidualHfr: residualHfr,
    );
  }

  LiveStackingNotifier(this._ref) : super(const LiveStackingState()) {
    _ref.listen(_storedFramingProvider, (_, value) {
      final framing = value.valueOrNull;
      if (framing != null &&
          !_framingEdited &&
          state.status == LiveStackingStatus.idle &&
          state.config.framing != framing) {
        state = state.copyWith(config: state.config.copyWith(framing: framing));
      }
    }, fireImmediately: true);
    // The saved alignment limit from star size; a stack takes it when it
    // starts.
    _ref.listen(
      appSettingsProvider.select(
        (settings) => settings.valueOrNull?.liveStackMaxAlignmentResidualHfr,
      ),
      (_, residualHfr) {
        if (residualHfr != null &&
            state.status == LiveStackingStatus.idle &&
            state.config.maxAlignmentResidualHfr != residualHfr) {
          state = state.copyWith(
            config: state.config.copyWith(
              maxAlignmentResidualHfr: residualHfr,
            ),
          );
        }
      },
      fireImmediately: true,
    );
    _ref.listen(backendProvider, (previous, next) {
      if (previous != null && !identical(previous, next)) {
        _framingEdited = false;
      }
      final authority = _sessionAuthority;
      if (authority == null || identical(authority, next)) return;

      // A stack belongs to the backend that started it. Detach immediately
      // when the app switches rigs so pending pixels from the old host cannot
      // appear under the new connection. A remote host keeps stacking when a
      // companion disconnects, but a local stack owns a process-wide native
      // singleton and must be released before the replacement host can use it.
      final session = _sessionService;
      final localService = session != null && !session.readsHost
          ? session
          : null;
      final starting = _startInFlight;
      final ingesting = _ingestChain;
      _invalidateSession();
      state = LiveStackingState(config: state.config);
      if (localService != null) {
        unawaited(
          () async {
            if (starting != null) {
              try {
                await starting;
              } catch (e) {
                // This is a join, not the owner of the error: whoever called
                // start() already receives that failure. We only need to know
                // the start settled so the stop below cannot race a half-built
                // native stacker — but record it so a stop that then also
                // misbehaves can be traced to the failed start.
                _logger.debug(
                  'Live stack start failed before the host swap; releasing the '
                  'local stacker anyway: $e',
                  source: 'LiveStackingNotifier',
                );
              }
            }
            try {
              await ingesting;
            } catch (e) {
              _logger.debug(
                'Live stack ingest settled with error before host-swap release: $e',
                source: 'LiveStackingNotifier',
              );
            }
            await localService.stop();
          }().catchError((Object error, StackTrace stackTrace) {
            _logger.error(
              'Failed to release old-host local stacker: $error\n$stackTrace',
              source: 'LiveStackingNotifier',
            );
          }),
        );
      }
    });
  }

  LoggingService get _logger => _ref.read(loggingServiceProvider);
  LiveStackingService get _service => _ref.read(liveStackingServiceProvider);

  /// On a linked client, fetches the viewed slot's pixels again after a
  /// failed fetch. Null while nothing failed.
  Timer? _fetchRetryTimer;

  /// Consecutive failed fetches of the host's pixels. Flips to error once
  /// sustained (not on a single transient blip).
  int _consecutiveFetchFailures = 0;

  /// Monotonically identifies the currently displayed stacking session.
  /// Canceling a timer cannot cancel an HTTP/FFI Future already in flight, so
  /// every completion also checks this generation and its backend authority.
  int _sessionGeneration = 0;
  SkotiqBackend? _sessionAuthority;
  LiveStackingService? _sessionService;

  /// Whether this session's stack is the linked host's.
  bool get _sessionOnHost {
    final service = _sessionService;
    return service != null && service.readsHost;
  }

  /// On a linked client, the pixel revision of each slot of the host's stack
  /// as the host's runtime channel last described it. Null until the channel
  /// has described a stack; nothing is fetched before.
  Map<String, int>? _hostRevisions;

  bool _fetchInFlight = false;
  Future<void>? _startInFlight;
  Future<void>? _stopInFlight;

  /// The host's newest description of its stack while this client's own
  /// start was settling, shown once the start has armed the stack.
  ({LiveStackSummary summary, SkotiqBackend backend})? _heldHostStack;
  Future<void>? _resetInFlight;
  Future<void> _ingestChain = Future<void>.value();

  LiveStackNight? _night;

  /// The frames already queued, including backfill from a newly armed session.
  @visibleForTesting
  Future<void> get queuedFrames => _ingestChain;

  /// Reuse an existing [Uint16List] without copying multi-megapixel buffers on
  /// the Flutter UI isolate.
  static Uint16List _asUint16List(List<int> data) =>
      data is Uint16List ? data : Uint16List.fromList(data);

  bool _isCurrentSession(int generation, Object authority) {
    return mounted &&
        generation == _sessionGeneration &&
        identical(authority, _sessionAuthority) &&
        _ref.scopeOver<Object>(backendProvider, authority).isCurrent;
  }

  void _invalidateSession() {
    _night = null;
    _hostRevisions = null;
    _heldHostStack = null;
    _sessionGeneration++;
    _cancelFetchRetry();
    _fetchInFlight = false;
    _consecutiveFetchFailures = 0;
    _sessionAuthority = null;
    _sessionService = null;
  }

  void _cancelFetchRetry() {
    _fetchRetryTimer?.cancel();
    _fetchRetryTimer = null;
  }

  Future<void> _trackStart(Future<void> Function() operation) {
    final active = _startInFlight;
    if (active != null) return active;
    final future = operation();
    _startInFlight = future;
    // The caller receives the outcome; this bookkeeping copy must not report
    // a failure a second time as unhandled.
    future.whenComplete(() {
      if (!identical(_startInFlight, future)) return;
      _startInFlight = null;
      _showHeldHostStack();
    }).ignore();
    return future;
  }

  /// Show what the host described while this client's start settled, when
  /// the start armed the stack. A description of no stack is not held: it
  /// predates the arm.
  void _showHeldHostStack() {
    final held = _heldHostStack;
    _heldHostStack = null;
    if (held == null ||
        !mounted ||
        _stopInFlight != null ||
        state.status != LiveStackingStatus.running) {
      return;
    }
    applyHostStack(held.summary, held.backend);
  }

  /// Arm the host's stacker. The host replays available lights, follows new
  /// captures, and publishes each slot revision for this client to fetch.
  Future<void> _armHost({LiveStackingConfig? config}) async {
    final stopping = _stopInFlight;
    if (stopping != null) await stopping;

    final backend = _ref.read(backendProvider);
    final service = _service;
    if (!service.readsHost) {
      state = state.copyWith(
        status: LiveStackingStatus.error,
        errorMessage: 'Remote live stacking requires a connected imaging host.',
      );
      return;
    }
    if (state.status == LiveStackingStatus.running &&
        identical(_sessionAuthority, backend)) {
      return;
    }

    final generation = ++_sessionGeneration;
    _sessionAuthority = backend;
    _sessionService = service;
    _consecutiveFetchFailures = 0;
    final effectiveConfig = config ?? state.config;
    state = LiveStackingState(
      status: LiveStackingStatus.running,
      isArmed: true,
      config: effectiveConfig,
    );
    try {
      final stats = await service.start(config: effectiveConfig);
      if (!_isCurrentSession(generation, backend)) return;
      state = state.copyWith(stats: stats);
      _logger.info(
        'Remote live stacking armed on host',
        source: 'LiveStackingNotifier',
      );
      unawaited(_fetchHostSlot(generation, backend));
    } catch (e) {
      if (!_isCurrentSession(generation, backend)) return;
      state = state.copyWith(
        status: LiveStackingStatus.error,
        errorMessage: userFacingError(e),
      );
      _logger.error(
        'Failed to arm remote live stacking: $e',
        source: 'LiveStackingNotifier',
      );
    }
  }

  /// Fetch the pixels of the viewed slot of the host's stack when the
  /// host's channel says they changed since this client last showed them,
  /// and again after the download while they keep changing. A failed fetch
  /// is retried after a pause; the third failure in a row is shown and the
  /// retries stop ([retryHostFetch] starts them again).
  Future<void> _fetchHostSlot(int generation, SkotiqBackend backend) async {
    final service = _sessionService;
    if (service == null ||
        !service.readsHost ||
        _fetchInFlight ||
        !_isCurrentSession(generation, backend) ||
        state.status != LiveStackingStatus.running) {
      return;
    }
    final slotKey = state.viewedFilterKey;
    final slotRevision = _hostRevisions?[slotKey];
    final shown = state.filterStacks[slotKey];
    if (slotRevision == null ||
        shown == null ||
        (shown.previewData != null && shown.revision == slotRevision)) {
      _cancelFetchRetry();
      return;
    }
    _cancelFetchRetry();
    _fetchInFlight = true;
    try {
      final result = await service.getCurrentResult(filterKey: slotKey);
      _fetchInFlight = false;
      if (!_isCurrentSession(generation, backend) ||
          state.status != LiveStackingStatus.running) {
        return;
      }
      _consecutiveFetchFailures = 0;
      _showSlot(slotKey, slotRevision, result);
    } catch (e) {
      _fetchInFlight = false;
      if (!_isCurrentSession(generation, backend) ||
          state.status != LiveStackingStatus.running) {
        return;
      }
      _consecutiveFetchFailures++;
      if (_consecutiveFetchFailures >= 3) {
        _logger.error(
          'Lost contact with host stacker: $e',
          source: 'LiveStackingNotifier',
        );
        // The host may still be stacking. Keep the session active so Stop is
        // available, but make the stale preview failure explicit and retryable.
        state = state.copyWith(errorMessage: 'Lost contact with host stacker');
        return;
      }
      _fetchRetryTimer = Timer(
        PollPace.stretch(const Duration(milliseconds: 2500)),
        () => unawaited(_fetchHostSlot(generation, backend)),
      );
      return;
    }
    if (state.viewedFilterKey != slotKey ||
        _hostRevisions?[slotKey] != slotRevision) {
      await _fetchHostSlot(generation, backend);
    }
  }

  /// The host's live stack as the host's runtime channel describes it, on a
  /// linked client. A stack the host runs, whoever armed it, is shown here
  /// and can be reset or stopped from here. When the host's stack ends, this
  /// client's view of it ends too; nothing is sent back to the host.
  void applyHostStack(LiveStackSummary? host, SkotiqBackend backend) {
    final service = _service;
    if (!service.readsHost) return;
    _hostRevisions = host == null
        ? null
        : {for (final slot in host.slots) slot.filterKey: slot.revision};
    // This client's own start or stop is settling; the host's next update
    // describes its outcome. A stack described during the start is shown
    // once the start has armed it.
    if (_startInFlight != null || _stopInFlight != null) {
      if (_stopInFlight == null) {
        _heldHostStack = host == null
            ? null
            : (summary: host, backend: backend);
      }
      return;
    }
    _heldHostStack = null;
    final onThisHost =
        state.status == LiveStackingStatus.running &&
        _sessionOnHost &&
        identical(_sessionAuthority, backend);
    if (host == null) {
      if (!onThisHost) return;
      _invalidateSession();
      state = LiveStackingState(config: state.config);
      return;
    }
    if (!onThisHost) {
      ++_sessionGeneration;
      _sessionAuthority = backend;
      _sessionService = service;
      _consecutiveFetchFailures = 0;
      state = LiveStackingState(
        status: LiveStackingStatus.running,
        isArmed: host.armed,
        config: host.config,
      );
    }
    final stacks = <String, FilterStackSnapshot>{
      for (final slot in host.slots)
        slot.filterKey:
            (state.filterStacks[slot.filterKey] ??
                    FilterStackSnapshot(
                      filterKey: slot.filterKey,
                      originX: slot.originX,
                      originY: slot.originY,
                      referenceWidth: slot.referenceWidth,
                      referenceHeight: slot.referenceHeight,
                    ))
                .copyWith(
                  stats: slot.stats,
                  channels: slot.channels,
                  hostRevision: slot.revision,
                  skippedFrames: slot.skippedFrames,
                  lastRejectReason: slot.stats.lastRejectReason,
                  lastRejectedAt: slot.stats.lastRejectedAt,
                  clearLastRejectReason: slot.stats.lastRejectReason == null,
                ),
    };
    final keys = stacks.keys.toList()..sort(compareLiveStackFilters);
    final selected = stacks.containsKey(state.selectedFilterKey)
        ? state.selectedFilterKey
        : keys.firstOrNull;
    final next = state.copyWith(
      config: host.config,
      isArmed: host.armed,
      filterStacks: Map<String, FilterStackSnapshot>.unmodifiable(stacks),
      frameLog: state.frameLog
          .where((e) => stacks.containsKey(e.filterKey))
          .toList(growable: false),
    );
    state = selected == null
        ? LiveStackingState(
            status: next.status,
            isArmed: next.isArmed,
            config: next.config,
          )
        : _mirrorSelectedFilter(next, stacks[selected]!);
    final authority = _sessionAuthority;
    if (authority != null) {
      unawaited(_fetchHostSlot(_sessionGeneration, authority));
    }
  }

  /// Show the current pixels and framing of [slotKey] at [revision].
  void _showSlot(String slotKey, int revision, LiveStackingResult result) {
    final known = state.filterStacks[slotKey];
    if (known == null) return;
    final snapshot = known.copyWith(
      stats: result.stats,
      previewData: _asUint16List(result.data),
      previewWidth: result.width,
      previewHeight: result.height,
      previewBinning: result.binning,
      originX: result.originX,
      originY: result.originY,
      referenceWidth: result.referenceWidth,
      referenceHeight: result.referenceHeight,
      channels: result.channels,
      lastFrameTotalPixels: result.width * result.height,
      revision: revision,
    );
    final next = state.copyWith(
      filterStacks: Map<String, FilterStackSnapshot>.unmodifiable({
        ...state.filterStacks,
        slotKey: snapshot,
      }),
      clearErrorMessage: true,
    );
    state = next.viewedFilterKey == slotKey
        ? _mirrorSelectedFilter(next, snapshot)
        : next;
  }

  /// Fetch the host's pixels again after they could not be fetched, without
  /// restarting the host stack.
  void retryHostFetch() {
    final service = _sessionService;
    final authority = _sessionAuthority;
    if (service == null ||
        !service.readsHost ||
        authority == null ||
        state.status != LiveStackingStatus.running ||
        !identical(service, _ref.read(liveStackingServiceProvider)) ||
        _ref.backendScopeOver(authority).isStale) {
      return;
    }
    _consecutiveFetchFailures = 0;
    state = state.copyWith(clearErrorMessage: true);
    unawaited(_fetchHostSlot(_sessionGeneration, authority));
  }

  /// Arm live stacking to automatically stack incoming captured frames without
  /// requiring the user to pick a reference file up front.
  ///
  /// A linked client arms the host's stacker. Here the session is armed in
  /// memory. During a run its earlier kept lights are queued before new ones.
  Future<void> arm({
    LiveStackingConfig? config,
    bool includeEarlierFrames = true,
  }) {
    if (_service.readsHost) {
      return _trackStart(() => _armHost(config: config));
    }
    return _trackStart(
      () =>
          _armLocal(config: config, includeEarlierFrames: includeEarlierFrames),
    );
  }

  Future<void> _armLocal({
    LiveStackingConfig? config,
    required bool includeEarlierFrames,
  }) async {
    final stopping = _stopInFlight;
    if (stopping != null) await stopping;
    final authority = _ref.read(backendProvider);
    if (state.status == LiveStackingStatus.running &&
        identical(_sessionAuthority, authority)) {
      if (!state.isArmed) {
        state = state.copyWith(isArmed: true);
      }
      return;
    }
    final generation = ++_sessionGeneration;
    _sessionAuthority = authority;
    _sessionService = _service;
    final effectiveConfig = config ?? await defaultConfig();
    if (!_isCurrentSession(generation, authority)) return;
    state = LiveStackingState(
      status: LiveStackingStatus.running,
      isArmed: true,
      config: effectiveConfig,
    );
    final sessionId = _ref.read(sessionStateProvider).dbSessionId;
    _night = null;
    if (includeEarlierFrames &&
        effectiveConfig.autoFeedEnabled &&
        sessionId != null) {
      final night = _night = LiveStackNight(
        sessionId,
        _ref.read(clockProvider).instant,
        longitude: _ref.read(appObserverLocationProvider)?.longitude,
      );
      final sequence = _ref.read(currentSequenceProvider);
      final progress = _ref.read(sequenceProgressProvider);
      final nodeId = progress.currentNodeId;
      final stepTarget = sequence == null || nodeId == null
          ? null
          : enclosingTargetHeader(sequence, nodeId);
      final targetName = progress.currentTarget ?? stepTarget?.targetName;
      final target = stepTarget?.targetName == targetName
          ? stepTarget
          : sequence?.targetHeaders
                .where((header) => header.targetName == targetName)
                .firstOrNull;
      final images = _ref.read(imagesDaoProvider);
      final targets = _ref.read(targetsDaoProvider);
      final sessions = _ref.read(sessionsDaoProvider);
      final pending = _ref
          .read(frameRegistrationTrackerProvider)
          .settlePending();
      bool stillReplaying() =>
          identical(_night, night) && _isCurrentSession(generation, authority);
      // Reserve the first place on the ingest queue before returning to the
      // camera. A verdict can reach both the database snapshot and the feed.
      unawaited(
        _enqueueIngest(() async {
          try {
            await pending;
            if (!stillReplaying()) return;
            final rows = await night.earlierFrames(
              images: images,
              sessions: sessions,
              targets: targets,
              targetSteps: target == null
                  ? const {}
                  : sequence!.descendantsOf(target.id).toSet(),
              targetName: targetName,
              catalogTargetId: target?.catalogTargetId,
            );
            for (final row in rows) {
              if (!stillReplaying()) return;
              if (night.take(row)) {
                await _ingestSavedRow(row, generation, authority);
              }
            }
          } catch (error) {
            if (!stillReplaying()) return;
            state = state.copyWith(
              errorMessage:
                  'Could not load earlier frames: ${userFacingError(error)}',
            );
            _logger.warning(
              'Could not load earlier frames: $error',
              source: 'LiveStackingNotifier',
            );
          }
        }),
      );
    }
    _logger.info('Local live stacking armed', source: 'LiveStackingNotifier');
  }

  Future<LiveStackingResult?> _ingestSavedRow(
    DbCapturedImage row,
    int generation,
    Object authority,
  ) => _ingestFrameFromFileWithMetadata(
    row.filePath,
    generation: generation,
    authority: authority,
    filter: normalizeLiveStackFilterKey(row.filter),
    exposureSecs: row.exposureDuration,
    hfr: row.hfr,
    starCount: row.starCount,
  );

  /// Switch which per-filter live stack is currently displayed on the canvas,
  /// Night Control, and Darkroom live pipeline.
  void selectFilter(String filterKey) {
    final snapshot = state.filterStacks[filterKey];
    if (snapshot == null) return;
    if (state.selectedFilterKey == filterKey) return;
    state = _mirrorSelectedFilter(
      state.copyWith(selectedFilterKey: filterKey),
      snapshot,
    );
    final authority = _sessionAuthority;
    if (_sessionOnHost && authority != null) {
      unawaited(_fetchHostSlot(_sessionGeneration, authority));
    }
  }

  /// Mirror [snapshot] onto the top-level preview/stats fields so legacy
  /// consumers (DepthLock, broadcast, existing preview widgets) stay in sync.
  LiveStackingState _mirrorSelectedFilter(
    LiveStackingState base,
    FilterStackSnapshot snapshot,
  ) {
    return base.copyWith(
      selectedFilterKey: snapshot.filterKey,
      stats: snapshot.stats,
      previewData: snapshot.previewData,
      clearPreviewData: snapshot.previewData == null,
      previewWidth: snapshot.previewWidth,
      previewHeight: snapshot.previewHeight,
      lastFrameSigmaRejectedPixels: snapshot.lastFrameSigmaRejectedPixels,
      lastFrameTotalPixels: snapshot.lastFrameTotalPixels,
      referenceImagePath: snapshot.referenceImagePath,
      clearReferenceImagePath: snapshot.referenceImagePath == null,
    );
  }

  List<LiveStackFrameEvent> _prependEvent(
    List<LiveStackFrameEvent> existing,
    LiveStackFrameEvent event,
  ) {
    const cap = 200;
    final next = <LiveStackFrameEvent>[event, ...existing];
    if (next.length > cap) next.removeRange(cap, next.length);
    return List<LiveStackFrameEvent>.unmodifiable(next);
  }

  /// Start a live stacking session from a reference image file, or, with
  /// [filterKey], that filter's slot in the running session.
  ///
  /// A failure is recorded in the state; with [throwOnFailure] it also
  /// completes the returned future with the stacker's error.
  Future<void> startFromFile(
    String referenceImagePath, {
    String? filterKey,
    LiveStackingConfig? config,
    bool throwOnFailure = false,
  }) {
    return _trackStart(
      () => _startFromFile(
        referenceImagePath,
        config: config,
        filterKey: filterKey,
        throwOnFailure: throwOnFailure,
      ),
    );
  }

  Future<void> _startFromFile(
    String referenceImagePath, {
    LiveStackingConfig? config,
    String? filterKey,
    bool throwOnFailure = false,
  }) async {
    final stopping = _stopInFlight;
    if (stopping != null) await stopping;
    final authority = _ref.read(backendProvider);
    final normalizedFilter = filterKey != null
        ? normalizeLiveStackFilterKey(filterKey)
        : null;
    final isAlreadyRunningOnAuthority =
        state.status == LiveStackingStatus.running &&
        identical(_sessionAuthority, authority);
    if (isAlreadyRunningOnAuthority &&
        (normalizedFilter == null ||
            state.filterStacks.containsKey(normalizedFilter))) {
      return;
    }

    final int generation;
    final LiveStackingConfig effectiveConfig;
    final LiveStackingService service;

    if (isAlreadyRunningOnAuthority) {
      generation = _sessionGeneration;
      effectiveConfig = config ?? state.config;
      service = _sessionService ?? _service;
    } else {
      generation = ++_sessionGeneration;
      _sessionAuthority = authority;
      service = _service;
      _sessionService = service;
      effectiveConfig =
          config ?? (service.readsHost ? state.config : await defaultConfig());
      if (!_isCurrentSession(generation, authority)) return;
      state = LiveStackingState(
        status: LiveStackingStatus.running,
        isArmed: true,
        config: effectiveConfig,
      );
    }

    try {
      final stats = await service.start(
        referenceImagePath: referenceImagePath,
        config: effectiveConfig,
        filterKey: normalizedFilter,
      );

      if (!_isCurrentSession(generation, authority)) return;

      // Recorded here rather than beside the status, so the state never names
      // a reference for a stack that failed to start: every frame after this
      // point is registered onto this file.
      if (!isAlreadyRunningOnAuthority) {
        state = state.copyWith(
          stats: stats,
          referenceImagePath: referenceImagePath,
        );
      }

      // Surface the reference frame as the initial preview.
      final result = await service.getCurrentResult(
        filterKey: normalizedFilter,
      );
      if (!_isCurrentSession(generation, authority)) return;

      final resolvedKey =
          normalizedFilter ?? normalizeLiveStackFilterKey(result.filterKey);
      final preview = _asUint16List(result.data);
      final totalPixels = result.width * result.height;
      final refEvent =
          result.lastEvent ??
          LiveStackFrameEvent(
            sequenceIndex: 1,
            filterKey: resolvedKey,
            sourceLabel: p.basename(referenceImagePath),
            accepted: true,
            timestamp: DateTime.now().toUtc(),
          );
      final snapshot = FilterStackSnapshot(
        filterKey: resolvedKey,
        stats: result.stats,
        previewData: preview,
        previewWidth: result.width,
        previewHeight: result.height,
        previewBinning: result.binning,
        originX: result.originX,
        originY: result.originY,
        referenceWidth: result.referenceWidth,
        referenceHeight: result.referenceHeight,
        channels: result.channels,
        lastFrameSigmaRejectedPixels: 0,
        lastFrameTotalPixels: totalPixels,
        referenceImagePath: referenceImagePath,
        revision: result.revision > 0 ? result.revision : 1,
        events: [refEvent],
      );

      final updatedStacks = Map<String, FilterStackSnapshot>.of(
        state.filterStacks,
      )..[resolvedKey] = snapshot;
      final updatedLog = _prependEvent(state.frameLog, refEvent);
      final nextSelected = state.selectedFilterKey ?? resolvedKey;
      final selectedSnap = updatedStacks[nextSelected] ?? snapshot;

      state = _mirrorSelectedFilter(
        state.copyWith(
          filterStacks: Map<String, FilterStackSnapshot>.unmodifiable(
            updatedStacks,
          ),
          selectedFilterKey: nextSelected,
          frameLog: updatedLog,
          clearErrorMessage: true,
        ),
        selectedSnap,
      );

      _logger.info(
        'Live stacking started for $resolvedKey: ${stats.stackedFrameCount} frames',
        source: 'LiveStackingNotifier',
      );
    } catch (e) {
      if (!_isCurrentSession(generation, authority)) return;
      if (!isAlreadyRunningOnAuthority) {
        state = state.copyWith(
          status: LiveStackingStatus.error,
          errorMessage: userFacingError(e),
        );
      } else {
        final key = normalizeLiveStackFilterKey(filterKey);
        final rejEvent = LiveStackFrameEvent(
          sequenceIndex: 1,
          filterKey: key,
          sourceLabel: p.basename(referenceImagePath),
          accepted: false,
          rejectionReason: userFacingError(e),
          timestamp: DateTime.now().toUtc(),
        );
        state = state.copyWith(
          frameLog: _prependEvent(state.frameLog, rejEvent),
        );
      }
      _logger.error(
        'Failed to start live stacking: $e',
        source: 'LiveStackingNotifier',
      );
      if (throwOnFailure) rethrow;
    }
  }

  /// Start a new live stacking session aligned to [referencePath], then add
  /// [framePaths] in order.
  ///
  /// Frames that are already on disk join the stack through [addFrames];
  /// frames captured afterwards arrive through [addFrameFromFile] as usual. On
  /// a linked client the host adds them itself once the reference is in, and
  /// its stack reaches this client as the host describes it, so the start
  /// settles before the frames are in.
  Future<void> startFromFrames(
    String referencePath,
    List<String> framePaths, {
    LiveStackingConfig? config,
  }) {
    return _trackStart(() async {
      await _startFromFile(referencePath, config: config);
      if (framePaths.isEmpty || state.status != LiveStackingStatus.running) {
        return;
      }
      final service = _sessionService;
      if (service is LinkedLiveStackingService) {
        final jobId = await service.addFramesOnHost(framePaths);
        unawaited(_reportHostCatchUp(service, jobId));
        return;
      }
      await addFrames(framePaths);
    });
  }

  /// Follow the host's add-frames job [jobId] and say so on this session
  /// when it ends without adding the frames.
  Future<void> _reportHostCatchUp(
    LinkedLiveStackingService service,
    String jobId,
  ) async {
    final generation = _sessionGeneration;
    final authority = _sessionAuthority;
    bool current() =>
        mounted &&
        authority != null &&
        _isCurrentSession(generation, authority);
    final RemoteJob job;
    try {
      job = await service.followAddFrames(jobId);
    } catch (error) {
      _logger.warning(
        'Lost track of the host adding the earlier frames (job $jobId): '
        '$error',
        source: 'LiveStackingNotifier',
      );
      if (current()) {
        state = state.copyWith(
          errorMessage:
              'Lost track of the host adding the earlier frames: '
              '${userFacingError(error)}',
        );
      }
      return;
    }
    final String? ended = switch (job.knownState) {
      JobState.succeeded => null,
      JobState.canceled => 'The host stopped adding the earlier frames.',
      _ =>
        'The host could not add the earlier frames: '
            '${job.error?['message'] ?? 'its job ended ${job.state}'}',
    };
    if (ended == null) return;
    _logger.warning('$ended (job $jobId)', source: 'LiveStackingNotifier');
    if (current()) state = state.copyWith(errorMessage: ended);
  }

  static bool _notCanceled() => false;

  /// Add [framePaths] to the running session in order, each as
  /// [addFrameFromFile] adds one, reporting the count examined so far to
  /// [onFrame]. A Stop, a host change or [canceled] ends it after the frame
  /// in flight. Returns how many frames joined the stack.
  Future<int> addFrames(
    List<String> framePaths, {
    void Function(int framesDone)? onFrame,
    bool Function() canceled = _notCanceled,
  }) async {
    final generation = _sessionGeneration;
    final authority = _sessionAuthority;
    var done = 0;
    var added = 0;
    for (final path in framePaths) {
      if (authority == null ||
          !_isCurrentSession(generation, authority) ||
          state.status != LiveStackingStatus.running ||
          canceled()) {
        break;
      }
      if (await addFrameFromFile(path) != null) added++;
      onFrame?.call(++done);
    }
    return added;
  }

  /// Run [body] after every earlier ingest step, including one that failed.
  ///
  /// A step that throws completes its own caller and must not fail the chain:
  /// the next step is attached with [Future.then], which never runs when the
  /// previous future completed with an error, so its completer would stay
  /// pending forever.
  ///
  /// With [propagate] a failing step completes its caller with the error
  /// instead of being logged here.
  Future<void> _enqueueIngest(
    Future<void> Function() body, {
    bool propagate = false,
  }) {
    final completer = Completer<void>();
    final settled = _ingestChain.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    final done = settled.then((_) async {
      try {
        await body();
      } catch (error, stackTrace) {
        if (propagate) {
          completer.completeError(error, stackTrace);
          return;
        }
        _logger.error(
          'Live stack ingest step failed: ${_stackErrorText(error)}',
          source: 'LiveStackingNotifier',
        );
      } finally {
        if (!completer.isCompleted) completer.complete();
      }
    });
    _ingestChain = done;
    return completer.future;
  }

  String _stackErrorText(Object error) {
    try {
      return error.toString();
    } catch (_) {
      // Driver exceptions may fail while formatting their own details.
      return Error.safeToString(error);
    }
  }

  /// Add a frame to the stack from a file, with optional filter routing and
  /// quality-gate metadata, and return the stacked result; null when the
  /// frame was skipped, started a new filter slot, or the session ended.
  ///
  /// Frame ingestion is serialized per session so rapid exposure bursts never
  /// load multiple multi-megapixel FITS files concurrently or race state
  /// updates, and queued frames are dropped once the session stops.
  ///
  /// A frame the stacker refuses is recorded in the state. With
  /// [throwOnFailure] the refusal also completes the returned future with the
  /// stacker's error, and so does a stack that is not running or ends before
  /// the frame was added.
  ///
  /// [slot] names a running filter stack the frame goes to, whatever
  /// [filter] and the one-stack-per-filter setting would choose.
  Future<LiveStackingResult?> addFrameFromFile(
    String imagePath, {
    String? slot,
    String? filter,
    double? exposureSecs,
    double? hfr,
    int? starCount,
    bool throwOnFailure = false,
    bool captured = false,
  }) async {
    final generation = _sessionGeneration;
    final authority = _sessionAuthority;
    if (_stopInFlight != null ||
        state.status != LiveStackingStatus.running ||
        authority == null) {
      if (throwOnFailure) throw StateError('Live stacker not initialized');
      return null;
    }
    LiveStackingResult? added;
    await _enqueueIngest(() async {
      if (!_isCurrentSession(generation, authority) ||
          state.status != LiveStackingStatus.running) {
        return;
      }
      final night = _night;
      if (captured && night != null) {
        await _ref.read(frameRegistrationTrackerProvider).settled(imagePath);
        if (!_isCurrentSession(generation, authority)) return;
        final row = await _ref
            .read(imagesDaoProvider)
            .getLatestImageByFilePath(imagePath);
        if (!_isCurrentSession(generation, authority)) return;
        if (row == null) {
          _logger.warning(
            'The saved frame $imagePath has no capture record to match to this stack.',
            source: 'LiveStackingNotifier',
          );
          return;
        }
        if (await night.takeIncoming(row, _ref.read(targetsDaoProvider)) &&
            _isCurrentSession(generation, authority)) {
          added = await _ingestSavedRow(row, generation, authority);
        }
        return;
      }
      added = await _ingestFrameFromFileWithMetadata(
        imagePath,
        generation: generation,
        authority: authority,
        slot: slot,
        filter: filter,
        exposureSecs: exposureSecs,
        hfr: hfr,
        starCount: starCount,
        throwOnFailure: throwOnFailure,
      );
    }, propagate: throwOnFailure);
    final result = added;
    if (result == null && throwOnFailure) {
      throw StateError('Live stacking stopped before $imagePath was added');
    }
    return result;
  }

  /// The stacked result after [imagePath] joined it; null when the frame was
  /// skipped, started a new filter slot, or the session ended meanwhile.
  Future<LiveStackingResult?> _ingestFrameFromFileWithMetadata(
    String imagePath, {
    required int generation,
    required Object authority,
    String? slot,
    String? filter,
    double? exposureSecs,
    double? hfr,
    int? starCount,
    bool throwOnFailure = false,
  }) async {
    if (state.status != LiveStackingStatus.running) return null;

    final targetFilter =
        slot ??
        (state.config.separateByFilter
            ? (filter != null
                  ? normalizeLiveStackFilterKey(filter)
                  : (state.selectedFilterKey ?? kDefaultLiveStackFilterKey))
            : (state.selectedFilterKey ?? kDefaultLiveStackFilterKey));

    // Evaluate optional pre-stacking quality gates with full transparency.
    final maxHfr = state.config.maxHfrPx;
    if (maxHfr != null && hfr != null && hfr.isFinite && hfr > maxHfr) {
      final reason =
          'Skipped by HFR gate: ${hfr.toStringAsFixed(2)} px > '
          '${maxHfr.toStringAsFixed(2)} px';
      _recordLocalGateRejection(
        filterKey: targetFilter,
        sourceLabel: p.basename(imagePath),
        reason: reason,
        detectedStars: starCount,
        exposureSecs: exposureSecs,
      );
      return null;
    }
    final minStars = state.config.minStarCount;
    if (minStars != null && starCount != null && starCount < minStars) {
      final reason =
          'Skipped by star-count gate: $starCount stars < $minStars required';
      _recordLocalGateRejection(
        filterKey: targetFilter,
        sourceLabel: p.basename(imagePath),
        reason: reason,
        detectedStars: starCount,
        exposureSecs: exposureSecs,
      );
      return null;
    }

    final service = _sessionService;
    final onHost = _sessionOnHost;

    // If locally armed (no stack yet) OR a brand-new filter arrived while
    // `separateByFilter` is active, initialize that filter's stack with this
    // frame as its reference!
    final needsNewFilterStack =
        slot == null &&
        !onHost &&
        service != null &&
        ((state.isArmed && state.filterStacks.isEmpty) ||
            (state.config.separateByFilter &&
                filter != null &&
                !state.filterStacks.containsKey(targetFilter)));

    if (needsNewFilterStack) {
      await _startFilterSlotInRunningSession(
        generation: generation,
        authority: authority,
        service: service,
        filterKey: targetFilter,
        referenceImagePath: imagePath,
        exposureSecs: exposureSecs,
      );
      return null;
    }

    try {
      final useExplicitFilter =
          slot != null ||
          (!onHost &&
              filter != null &&
              state.filterStacks.containsKey(targetFilter));
      final result = await service!.addFrameFromFile(
        imagePath,
        filterKey: useExplicitFilter ? targetFilter : null,
      );

      if (!_isCurrentSession(generation, authority) ||
          state.status != LiveStackingStatus.running) {
        return null;
      }

      _applyAcceptedResult(
        result: result,
        fallbackFilterKey: targetFilter,
        sourceLabel: p.basename(imagePath),
        exposureSecs: exposureSecs,
      );
      return result;
    } catch (e) {
      if (!mounted) return null;
      _logger.warning('Frame rejected: $e', source: 'LiveStackingNotifier');
      await _publishRejectionStats(
        generation,
        authority,
        e,
        filterKey:
            slot ??
            ((filter != null && state.filterStacks.containsKey(targetFilter))
                ? targetFilter
                : null),
        sourceLabel: p.basename(imagePath),
        exposureSecs: exposureSecs,
      );
      if (throwOnFailure) rethrow;
      return null;
    }
  }

  Future<void> _startFilterSlotInRunningSession({
    required int generation,
    required Object authority,
    required LiveStackingService service,
    required String filterKey,
    required String referenceImagePath,
    double? exposureSecs,
  }) async {
    try {
      await service.start(
        referenceImagePath: referenceImagePath,
        config: state.config,
        filterKey: filterKey,
      );
      if (!_isCurrentSession(generation, authority) ||
          state.status != LiveStackingStatus.running) {
        return;
      }
      final result = await service.getCurrentResult(filterKey: filterKey);
      if (!_isCurrentSession(generation, authority) ||
          state.status != LiveStackingStatus.running) {
        return;
      }
      final resolvedKey = normalizeLiveStackFilterKey(filterKey);
      final preview = _asUint16List(result.data);
      final totalPixels = result.width * result.height;
      final event =
          result.lastEvent ??
          LiveStackFrameEvent(
            sequenceIndex: 1,
            filterKey: resolvedKey,
            sourceLabel: p.basename(referenceImagePath),
            accepted: true,
            exposureSecs: exposureSecs,
            timestamp: DateTime.now().toUtc(),
          );
      final snapshot = FilterStackSnapshot(
        filterKey: resolvedKey,
        stats: result.stats,
        previewData: preview,
        previewWidth: result.width,
        previewHeight: result.height,
        previewBinning: result.binning,
        originX: result.originX,
        originY: result.originY,
        referenceWidth: result.referenceWidth,
        referenceHeight: result.referenceHeight,
        channels: result.channels,
        lastFrameSigmaRejectedPixels: 0,
        lastFrameTotalPixels: totalPixels,
        referenceImagePath: referenceImagePath,
        revision: result.revision > 0 ? result.revision : 1,
        events: [event],
      );
      final updatedStacks = Map<String, FilterStackSnapshot>.of(
        state.filterStacks,
      )..[resolvedKey] = snapshot;
      final nextSelected = state.selectedFilterKey ?? resolvedKey;
      final selectedSnap = updatedStacks[nextSelected] ?? snapshot;
      state = _mirrorSelectedFilter(
        state.copyWith(
          filterStacks: Map<String, FilterStackSnapshot>.unmodifiable(
            updatedStacks,
          ),
          selectedFilterKey: nextSelected,
          frameLog: _prependEvent(state.frameLog, event),
          clearErrorMessage: true,
        ),
        selectedSnap,
      );
      _logger.info(
        'Started per-filter live stack for $resolvedKey from '
        '${p.basename(referenceImagePath)}',
        source: 'LiveStackingNotifier',
      );
    } catch (e) {
      if (!_isCurrentSession(generation, authority) ||
          state.status != LiveStackingStatus.running) {
        return;
      }
      _logger.warning(
        'Could not start filter stack $filterKey from $referenceImagePath: $e',
        source: 'LiveStackingNotifier',
      );
      _recordLocalGateRejection(
        filterKey: filterKey,
        sourceLabel: p.basename(referenceImagePath),
        reason: userFacingError(e),
        gate: false,
        exposureSecs: exposureSecs,
      );
    }
  }

  /// Record a frame left out of [filterKey]'s stack before the stacker took
  /// it: by a quality [gate], or because the stack could not start from it.
  void _recordLocalGateRejection({
    required String filterKey,
    required String sourceLabel,
    required String reason,
    bool gate = true,
    int? detectedStars,
    double? exposureSecs,
  }) {
    final existing = state.filterStacks[filterKey];
    final seq = (existing?.stats.totalFramesAttempted ?? 0) + 1;
    final event = LiveStackFrameEvent(
      sequenceIndex: seq,
      filterKey: filterKey,
      sourceLabel: sourceLabel,
      accepted: false,
      rejectionReason: reason,
      detectedStars: detectedStars,
      exposureSecs: exposureSecs,
      timestamp: DateTime.now().toUtc(),
    );
    _logger.info(
      'Live stack frame skipped ($filterKey): $reason',
      source: 'LiveStackingNotifier',
    );
    final updatedStacks = Map<String, FilterStackSnapshot>.of(
      state.filterStacks,
    );
    final updated = existing?.copyWith(
      events: _prependEvent(existing.events, event),
      skippedFrames: existing.skippedFrames + (gate ? 1 : 0),
      lastRejectReason: reason,
      lastRejectedAt: event.timestamp,
    );
    if (updated != null) updatedStacks[filterKey] = updated;
    state = state.copyWith(
      stats: updated != null && state.selectedFilterKey == filterKey
          ? updated.stats
          : state.stats,
      filterStacks: Map<String, FilterStackSnapshot>.unmodifiable(
        updatedStacks,
      ),
      frameLog: _prependEvent(state.frameLog, event),
    );
  }

  void _applyAcceptedResult({
    required LiveStackingResult result,
    required String fallbackFilterKey,
    required String sourceLabel,
    double? exposureSecs,
  }) {
    final resolvedKey = result.filterKey != kDefaultLiveStackFilterKey
        ? result.filterKey
        : fallbackFilterKey;
    final previousSnap = state.filterStacks[resolvedKey];
    final previousTotal =
        previousSnap?.stats.totalSigmaRejectedPixels ??
        state.stats.totalSigmaRejectedPixels;
    final newTotal = result.stats.totalSigmaRejectedPixels;
    final perFrameRejected = newTotal >= previousTotal
        ? newTotal - previousTotal
        : 0;
    final totalPixels = result.width * result.height;
    final preview = _asUint16List(result.data);
    final event =
        result.lastEvent ??
        LiveStackFrameEvent(
          sequenceIndex: result.stats.totalFramesAttempted,
          filterKey: resolvedKey,
          sourceLabel: sourceLabel,
          accepted: true,
          sigmaRejectedPixels: perFrameRejected,
          exposureSecs: exposureSecs,
          timestamp: DateTime.now().toUtc(),
        );
    final nextRevision = result.revision > 0
        ? result.revision
        : ((previousSnap?.revision ?? 0) + 1);
    final updatedSnap = FilterStackSnapshot(
      filterKey: resolvedKey,
      stats: result.stats,
      previewData: preview,
      previewWidth: result.width,
      previewHeight: result.height,
      previewBinning: result.binning,
      originX: result.originX,
      originY: result.originY,
      referenceWidth: result.referenceWidth,
      referenceHeight: result.referenceHeight,
      channels: result.channels,
      lastFrameSigmaRejectedPixels: perFrameRejected,
      lastFrameTotalPixels: totalPixels,
      referenceImagePath:
          previousSnap?.referenceImagePath ?? state.referenceImagePath,
      revision: nextRevision,
      events: _prependEvent(previousSnap?.events ?? const [], event),
      skippedFrames: previousSnap?.skippedFrames ?? 0,
      // A host's stats name its latest reject; the native stacker's do not,
      // and this side's record of it stands.
      lastRejectReason:
          result.stats.lastRejectReason ?? previousSnap?.lastRejectReason,
      lastRejectedAt: result.stats.lastRejectReason != null
          ? result.stats.lastRejectedAt
          : previousSnap?.lastRejectedAt,
    );
    final updatedStacks = Map<String, FilterStackSnapshot>.of(
      state.filterStacks,
    )..[resolvedKey] = updatedSnap;
    final nextSelected = state.selectedFilterKey ?? resolvedKey;
    final selectedSnap = updatedStacks[nextSelected] ?? updatedSnap;

    state = _mirrorSelectedFilter(
      state.copyWith(
        filterStacks: Map<String, FilterStackSnapshot>.unmodifiable(
          updatedStacks,
        ),
        selectedFilterKey: nextSelected,
        frameLog: _prependEvent(state.frameLog, event),
      ),
      selectedSnap,
    );
  }

  /// Publish the stacker's own tally after it REFUSED a frame.
  ///
  /// A refusal still counts: the engine increments `totalFramesAttempted` and
  /// `rejectedAlignmentFailures` before returning the error, so the panel
  /// shows every refused frame. A tally that cannot be read back leaves the
  /// previous counters standing rather than replaced by a guess.
  Future<void> _publishRejectionStats(
    int generation,
    Object authority,
    Object error, {
    String? filterKey,
    String? sourceLabel,
    double? exposureSecs,
  }) async {
    if (!_isCurrentSession(generation, authority) ||
        state.status != LiveStackingStatus.running) {
      return;
    }
    LiveStackingStats? stats;
    if (error is LiveStackingFrameRejected) {
      stats = error.stats;
    } else {
      try {
        stats = await _sessionService?.getStats(filterKey: filterKey);
      } catch (e) {
        _logger.debug(
          'Live stacker rejection stats read failed: $e',
          source: 'LiveStackingNotifier',
        );
        return;
      }
    }
    if (stats == null) return;
    if (!_isCurrentSession(generation, authority) ||
        state.status != LiveStackingStatus.running) {
      return;
    }

    // A frame sent with no filter goes to the stack the stacker has open,
    // and the stats it was refused with name that stack.
    final refusedBy = stats.filter == null
        ? null
        : normalizeLiveStackFilterKey(stats.filter);
    final resolvedKey =
        filterKey ??
        (state.filterStacks.containsKey(refusedBy) ? refusedBy : null) ??
        state.selectedFilterKey ??
        kDefaultLiveStackFilterKey;
    final rejEvent = LiveStackFrameEvent(
      sequenceIndex: stats.totalFramesAttempted,
      filterKey: resolvedKey,
      sourceLabel: sourceLabel ?? 'frame',
      accepted: false,
      rejectionReason: userFacingError(error),
      exposureSecs: exposureSecs,
      timestamp: DateTime.now().toUtc(),
    );

    final updatedStacks = Map<String, FilterStackSnapshot>.of(
      state.filterStacks,
    );
    final existing = updatedStacks[resolvedKey];
    final updated = existing?.copyWith(
      stats: stats,
      events: _prependEvent(existing.events, rejEvent),
      lastRejectReason: rejEvent.rejectionReason,
      lastRejectedAt: rejEvent.timestamp,
    );
    if (updated != null) updatedStacks[resolvedKey] = updated;

    final shouldMirrorTopLevel =
        state.selectedFilterKey == null ||
        state.selectedFilterKey == resolvedKey;

    state = state.copyWith(
      stats: shouldMirrorTopLevel
          ? (updated?.stats ??
                stats.withLastReject(
                  rejEvent.rejectionReason,
                  rejEvent.timestamp,
                ))
          : state.stats,
      filterStacks: Map<String, FilterStackSnapshot>.unmodifiable(
        updatedStacks,
      ),
      frameLog: _prependEvent(state.frameLog, rejEvent),
    );
  }

  /// [applyConfig], with a failure to reach the running stack logged.
  void updateConfig(LiveStackingConfig config) {
    unawaited(
      applyConfig(config).catchError((Object e) {
        _logger.warning(
          'Live stacking settings were not applied to the running stack: $e',
          source: 'LiveStackingNotifier',
        );
      }),
    );
  }

  /// Use [config] from now on. A running stack takes its runtime-mutable
  /// parameters (sigma clipping, alignment gates, star detection) from the
  /// next frame on, keeping what it has accumulated; a stack on the linked
  /// host is told too, armed or stacking. Completes with the stacker's error
  /// when the running stack refuses them.
  Future<void> applyConfig(LiveStackingConfig config) async {
    final before = state.config;
    final reframing = before.framing != config.framing;
    if (reframing) _framingEdited = true;
    state = state.copyWith(config: config);
    final service = _sessionService;
    if (state.status == LiveStackingStatus.running &&
        service != null &&
        (service.readsHost || state.filterStacks.isNotEmpty)) {
      if (reframing) {
        final generation = _sessionGeneration;
        final authority = _sessionAuthority;
        await _enqueueIngest(() async {
          if (authority == null || !_isCurrentSession(generation, authority)) {
            return;
          }
          try {
            await service.updateLiveConfig(config, editedFrom: before);
          } catch (_) {
            if (_isCurrentSession(generation, authority) &&
                state.config.framing == config.framing) {
              state = state.copyWith(
                config: state.config.copyWith(framing: before.framing),
              );
            }
            rethrow;
          }
          if (!_isCurrentSession(generation, authority)) return;
          final viewed = state.viewedFilterKey;
          final keys = [
            if (state.filterStacks.containsKey(viewed)) viewed,
            ...state.filterStacks.keys.where((k) => k != viewed),
          ];
          for (final key in keys) {
            final result = await service.getCurrentResult(filterKey: key);
            if (!_isCurrentSession(generation, authority)) return;
            _showSlot(key, result.revision, result);
          }
        }, propagate: true);
      } else {
        await service.updateLiveConfig(config, editedFrom: before);
      }
    }
    if (reframing && state.config.framing == config.framing) {
      await _ref
          .read(databaseProvider)
          .settingsDao
          .setSetting(AppSettingDefs.liveStackFraming.key, config.framing.name);
      if (mounted) _ref.invalidate(_storedFramingProvider);
    }
    if (before.maxAlignmentResidualHfr != config.maxAlignmentResidualHfr &&
        state.config.maxAlignmentResidualHfr ==
            config.maxAlignmentResidualHfr) {
      await _ref
          .read(appSettingsProvider.notifier)
          .set(
            AppSettingDefs.liveStackMaxAlignmentResidualHfr,
            config.maxAlignmentResidualHfr,
          );
    }
  }

  /// Reset one specific filter stack while preserving other active filters.
  ///
  /// With [throwOnFailure] a failure also completes the returned future with
  /// the stacker's error.
  Future<void> resetFilter(String filterKey, {bool throwOnFailure = false}) {
    final normalizedKey = normalizeLiveStackFilterKey(filterKey);
    if (state.status != LiveStackingStatus.running) {
      return Future<void>.value();
    }
    final authority = _sessionAuthority;
    if (authority == null) return Future<void>.value();
    final generation = _sessionGeneration;

    return _enqueueIngest(() async {
      if (!_isCurrentSession(generation, authority) ||
          state.status != LiveStackingStatus.running) {
        return;
      }
      final existing = state.filterStacks[normalizedKey];
      if (existing == null) return;
      try {
        await _sessionService!.reset(filterKey: normalizedKey);
        if (!_isCurrentSession(generation, authority)) return;
        final latest = state.filterStacks[normalizedKey] ?? existing;
        final cleared = latest.copyWith(
          stats: const LiveStackingStats(),
          clearPreviewData: true,
          previewWidth: 0,
          previewHeight: 0,
          lastFrameSigmaRejectedPixels: 0,
          lastFrameTotalPixels: 0,
          revision: latest.revision + 1,
          events: const [],
          skippedFrames: 0,
          clearLastRejectReason: true,
        );
        final updatedStacks = Map<String, FilterStackSnapshot>.of(
          state.filterStacks,
        )..[normalizedKey] = cleared;
        final nextState = state.copyWith(
          filterStacks: Map<String, FilterStackSnapshot>.unmodifiable(
            updatedStacks,
          ),
          frameLog: state.frameLog
              .where((e) => e.filterKey != normalizedKey)
              .toList(growable: false),
        );
        state = state.selectedFilterKey == normalizedKey
            ? _mirrorSelectedFilter(nextState, cleared)
            : nextState;
      } catch (e) {
        if (!_isCurrentSession(generation, authority)) return;
        state = state.copyWith(
          errorMessage:
              'Failed to reset $normalizedKey stack: ${userFacingError(e)}',
        );
        if (throwOnFailure) rethrow;
      }
    }, propagate: throwOnFailure);
  }

  /// Stop and release a single filter stack. If it was the last remaining
  /// filter, stops the entire session cleanly.
  ///
  /// With [throwOnFailure] a failure also completes the returned future with
  /// the stacker's error.
  Future<void> stopFilter(
    String filterKey, {
    bool throwOnFailure = false,
  }) async {
    final normalizedKey = normalizeLiveStackFilterKey(filterKey);
    if (!state.filterStacks.containsKey(normalizedKey)) return;
    if (!_sessionOnHost && state.filterStacks.length <= 1) {
      await stop(throwOnFailure: throwOnFailure);
      return;
    }
    final authority = _sessionAuthority;
    if (authority == null) return;
    final generation = _sessionGeneration;
    var stopWholeSession = false;

    await _enqueueIngest(() async {
      if (!_isCurrentSession(generation, authority)) return;
      if (!state.filterStacks.containsKey(normalizedKey)) return;
      if (!_sessionOnHost && state.filterStacks.length <= 1) {
        stopWholeSession = true;
        return;
      }
      try {
        await _sessionService?.stop(filterKey: normalizedKey);
        if (!_isCurrentSession(generation, authority)) return;
        final updatedStacks = Map<String, FilterStackSnapshot>.of(
          state.filterStacks,
        )..remove(normalizedKey);
        if (updatedStacks.isEmpty) {
          // A linked viewer can know fewer slots than its host. Its final
          // named stop ends this view without releasing any other host slot.
          _invalidateSession();
          state = LiveStackingState(config: state.config);
          return;
        }
        final remainingKeys = updatedStacks.keys.toList()
          ..sort(compareLiveStackFilters);
        final nextSelected = state.selectedFilterKey == normalizedKey
            ? remainingKeys.first
            : (state.selectedFilterKey ?? remainingKeys.first);
        final selectedSnap = updatedStacks[nextSelected]!;
        state = _mirrorSelectedFilter(
          state.copyWith(
            filterStacks: Map<String, FilterStackSnapshot>.unmodifiable(
              updatedStacks,
            ),
            selectedFilterKey: nextSelected,
            frameLog: state.frameLog
                .where((e) => e.filterKey != normalizedKey)
                .toList(growable: false),
          ),
          selectedSnap,
        );
      } catch (e) {
        if (!_isCurrentSession(generation, authority)) return;
        state = state.copyWith(
          errorMessage:
              'Failed to stop $normalizedKey stack: ${userFacingError(e)}',
        );
        if (throwOnFailure) rethrow;
      }
    }, propagate: throwOnFailure);
    if (stopWholeSession) {
      await stop(throwOnFailure: throwOnFailure);
    }
  }

  /// Reset the stack (clear accumulated data, keep reference).
  Future<void> reset() {
    final active = _resetInFlight;
    if (active != null) return active;
    final future = _reset();
    _resetInFlight = future;
    future.whenComplete(() {
      if (identical(_resetInFlight, future)) _resetInFlight = null;
    });
    return future;
  }

  Future<void> _reset() async {
    _night = null;
    final starting = _startInFlight;
    if (starting != null) await starting;
    try {
      await _ingestChain;
    } catch (e) {
      _logger.debug(
        'Live stack ingest settled with error before lifecycle operation: $e',
        source: 'LiveStackingNotifier',
      );
    }
    final authority = _sessionAuthority;
    if (authority == null || state.status != LiveStackingStatus.running) return;
    final generation = ++_sessionGeneration;
    _cancelFetchRetry();
    try {
      final service = _sessionService!;
      final onHost = service.readsHost;
      final existingFilterKeys = state.filterStacks.keys.toList(
        growable: false,
      );
      final hasNamedFilter = existingFilterKeys.any(
        (key) => key != kDefaultLiveStackFilterKey,
      );
      if (onHost) {
        await service.reset();
      } else if (existingFilterKeys.length > 1 || hasNamedFilter) {
        for (final key in existingFilterKeys) {
          await service.reset(filterKey: key);
        }
      } else if (existingFilterKeys.isNotEmpty || !state.isArmed) {
        await service.reset();
      }
      if (!_isCurrentSession(generation, authority)) return;
      // Rebuild from scratch (preserving config) so per-frame counters and the
      // old reference identity drop alongside the cleared cumulative stats.
      state = LiveStackingState(
        status: state.status,
        isArmed: state.isArmed,
        config: state.config,
      );
      if (onHost) unawaited(_fetchHostSlot(generation, authority));
    } catch (e) {
      if (!_isCurrentSession(generation, authority)) return;
      _logger.error(
        'Failed to reset stacker: $e',
        source: 'LiveStackingNotifier',
      );
      state = state.copyWith(
        errorMessage: 'Failed to reset stack: ${userFacingError(e)}',
      );
      if (_sessionOnHost) unawaited(_fetchHostSlot(generation, authority));
    }
  }

  /// Stop stacking and release resources.
  ///
  /// With [throwOnFailure] a failure other than "nothing was started" also
  /// completes the returned future with the stacker's error. A stop already
  /// in flight is joined as it is.
  Future<void> stop({bool throwOnFailure = false}) =>
      _trackStop(throwOnFailure: throwOnFailure);

  Future<void> _trackStop({required bool throwOnFailure}) {
    final active = _stopInFlight;
    if (active != null) return active;
    final future = _stop(throwOnFailure: throwOnFailure);
    _stopInFlight = future;
    // The caller receives the outcome; this bookkeeping copy must not report
    // a failure a second time as unhandled.
    future.whenComplete(() {
      if (identical(_stopInFlight, future)) _stopInFlight = null;
    }).ignore();
    return future;
  }

  Future<void> _stop({required bool throwOnFailure}) async {
    final config = state.config;
    final authority = _sessionAuthority ?? _ref.read(backendProvider);
    final service = _sessionService;
    final onHost = _sessionOnHost;
    final generation = ++_sessionGeneration;
    _cancelFetchRetry();
    _fetchInFlight = false;
    _consecutiveFetchFailures = 0;
    try {
      // A Stop racing Start or an in-flight frame ingest must be ordered after
      // both settle; otherwise Start/ingest can create a native stacker after
      // Stop runs or Stop can skip releasing it.
      final starting = _startInFlight;
      if (starting != null) await starting;
      try {
        await _ingestChain;
      } catch (_) {
        // Ingest errors are owned by their callers.
      }
      await service?.stop();
    } catch (e, stackTrace) {
      // An armed session that never received a frame has no native slot.
      // api_stacking_stop reports that as "not initialized". The stop still
      // succeeded: the in-flight start/ingest above was waited out, and
      // nothing was ever started. Any other failure leaves the session up.
      final message = _stackErrorText(e);
      if (!message.toLowerCase().contains('live stacker not initialized')) {
        _logger.error(
          'Failed to stop stacker: $message',
          source: 'LiveStackingNotifier',
        );
        if (mounted &&
            generation == _sessionGeneration &&
            identical(authority, _sessionAuthority)) {
          state = state.copyWith(
            errorMessage: 'Failed to stop stack: ${userFacingError(e)}',
          );
          if (onHost &&
              authority != null &&
              state.status == LiveStackingStatus.running) {
            unawaited(_fetchHostSlot(generation, authority));
          }
        }
        if (throwOnFailure) Error.throwWithStackTrace(e, stackTrace);
        return;
      }
    }

    if (!mounted || generation != _sessionGeneration) return;
    _sessionAuthority = null;
    _sessionService = null;
    _night = null;
    state = LiveStackingState(config: config);
  }

  @override
  void dispose() {
    _invalidateSession();
    super.dispose();
  }
}

final liveStackingProvider =
    StateNotifierProvider<LiveStackingNotifier, LiveStackingState>((ref) {
      return LiveStackingNotifier(ref);
    });
