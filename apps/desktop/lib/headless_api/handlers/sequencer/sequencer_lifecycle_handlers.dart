part of '../sequencer_handlers.dart';

/// Executor states in which no run is in flight — the one deny-list every
/// control verb here answers "was anything running?" from.
///
/// A DENY-list of terminal/idle states rather than an allow-list of active
/// ones, and that direction is deliberate. The executor also reports
/// `stopping` and `recovering`, both of which are runs very much in flight —
/// a sequence sitting in `recovering` (retrying after unsafe weather, a lost
/// guide star, a failed slew) is exactly what an operator reaches for Stop or
/// Pause over. An allow-list of {running, paused} would answer
/// `wasRunning: false` there, telling the operator nothing was running when
/// something was. Any state added later therefore counts as a live run until
/// it is explicitly listed here.
const Set<String> _kNoRunInFlightStates = {
  'idle',
  'completed',
  'failed',
  'cancelled',
  'stopped',
  'error',
};

/// Lifecycle verbs: status/editor-sequence reads, start, stop, pause,
/// resume, skip, reset, load and load-and-start.
extension _SequencerLifecycle on SequencerHandlers {
  Future<Response> _handleSequencerStatus(Request request) async {
    final backend = container.read(sequencerBackendProvider);
    final status = await backend.sequencerGetStatus();

    // Mirror the master's live run-vitals onto the status payload so a slave can
    // reconstruct its Session Vitals tile (the local executor never populates
    // liveSequenceStatsProvider on a slave). Null when no run is active.
    final liveStats = container.read(liveSequenceStatsProvider);
    final Map<String, dynamic>? runVitals = liveStats == null
        ? null
        : {
            'startTime': liveStats.startTime.toWireTime(),
            if (liveStats.endTime != null)
              'endTime': liveStats.endTime!.toWireTime(),
            'framesCaptured': liveStats.framesCaptured,
            'framesRejected': liveStats.framesRejected,
            'integrationSecs': liveStats.integrationSecs,
            'triggerFires': liveStats.triggerFires,
            'autofocusRuns': liveStats.autofocusRuns,
            'meridianFlips': liveStats.meridianFlips,
            'ditherCount': liveStats.ditherCount,
            'warningMessages': liveStats.warningMessages,
            // Errors were missing from the mirror, so a remote operator saw a
            // run that looked healthy even after (e.g.) its meridian flip had
            // failed. The vitals must carry the bad news too.
            'errorMessages': liveStats.errorMessages,
            // WHY the run ended badly, and where its rejects went. Monitoring
            // this endpoint through a live failure gave the frame counts and
            // the error list but no answer to "which of these ended the run",
            // and the run's last error is the cancelled teardown step, not its
            // cause. Omitted while the run is healthy rather than sent as a
            // null a client would render as "no cause".
            if (liveStats.terminalCause != null)
              'terminalCause': liveStats.terminalCause,
            if (liveStats.rejectFolder != null)
              'rejectFolder': liveStats.rejectFolder,
          };

    // The name of the TARGET this run is on. Every other field here describes
    // the executor's position in the tree, so the surfaces that ask "what is
    // the rig pointed at" had nothing to read: the web dashboard's "Current
    // target" fell back to the imaging session's name — which on a headless
    // run is the SEQUENCE's name — and then to the current node's, so it read
    // "M long night" for a target called "M Long Field" and "Live root" once
    // the run ended. `SequenceProgress.currentTarget` is the field that
    // carries the answer, and `/api/run-watch/snapshot` already publishes it.
    // Null until a TargetHeader names one; a client renders that as unknown.
    final progressRecord = container.read(sequenceProgressProvider);
    final currentTarget = progressRecord.currentTarget;

    // Why guiding is stopped or held, so a watcher never reads an
    // autofocus, a flip or a tracking-limit hold as lost guiding. Null while
    // guiding runs.
    final guidingStopReason = container.read(guidingStopReasonProvider);

    return jsonOk({
      'state': status.state,
      'guidingStopReason': guidingStopReason,
      'guidingStopReasonText': guidingStopReasonText(guidingStopReason),
      'currentNodeId': status.currentNodeId,
      'currentNodeName': status.currentNodeName,
      'currentTarget': currentTarget,
      'progress': _publishedProgress(progressRecord, status),
      'message': status.message,
      // While paused: whether the step the run was in has finished, so a
      // client knows when the rig is free to act on. Null when not paused.
      'pausedIdle': container.read(pausedRunIdleProvider),
      // A manual action holds the run paused: Resume and Skip are refused
      // until the action releases it.
      'heldByAction': status.heldByAction,
      if (runVitals != null) 'runVitals': runVitals,
    });
  }

  /// The run's completion fraction, or null when no run has ever written one.
  ///
  /// The native status starts every counter at zero, so a rig that has never
  /// exposed a frame published `progress: 0.0` while every neighbouring field
  /// in the same payload — node id, node name, target, message — correctly
  /// came back null, and the web dashboard duly asserted "Progress 0%" with
  /// `aria-valuenow="0"` about a fresh install. Zero of zero planned is not a
  /// measurement, it is the absence of one.
  ///
  /// `/api/run-watch/snapshot` has answered that with null since
  /// `run_watch_handlers.dart`'s `_neverRanProgressJson`, on this same
  /// predicate: [SequenceProgress] still equal to its constructed default —
  /// true only until the first write lands on the record. The two wires
  /// describing one rig now agree. A rig that HAS run keeps its real figure,
  /// including the 0.0 a run reports in its first instants.
  Object? _publishedProgress(SequenceProgress record, SequencerStatus status) {
    if (record == const SequenceProgress()) return null;
    return status.progress;
  }

  /// GET /api/sequencer/editor-sequence.
  ///
  /// The plan open in this host's editor, or `{open: false}`. Linked clients
  /// follow the plan through the `openPlan` runtime channel; this is for the
  /// dashboard, scripts and clients older than the channel.
  Future<Response> _handleSequencerEditorSequence(Request request) async {
    final sequence = container.read(currentSequenceProvider);
    if (sequence == null) {
      return jsonOk({'open': false});
    }
    final Map<String, dynamic> document;
    try {
      document = openPlanDocument(
        container.read(sequenceFileServiceProvider),
        sequence,
        unsaved: container.read(currentSequenceProvider.notifier).isDirty,
        owner: container.read(activePlanOwnerProvider),
      );
    } catch (e) {
      _logInfo(
        '[API] GET /api/sequencer/editor-sequence: serialize failed: $e',
      );
      return jsonOk({'open': false});
    }
    return jsonOk({'open': true, ...document});
  }

  /// PUT /api/sequencer/editor-sequence.
  ///
  /// A remote client writes its open plan into this host's editor, so the
  /// host runs, saves and mirrors the plan the client's operator sees. The
  /// last writer wins: when the host's own unsaved edits are replaced, the
  /// host operator is told. Refused with 409 while a run holds the editor.
  Future<Response> _handleSequencerPutEditorSequence(Request request) async {
    final payload = await readJsonObject(request);
    final open = optionalBool(payload, 'open') ?? true;
    final isDirty = optionalBool(payload, 'isDirty') ?? false;
    Sequence? incoming;
    if (open) {
      final raw = payload['sequence'];
      if (raw is! Map) {
        throw BadRequestError(field: 'sequence', expected: 'object');
      }
      try {
        incoming = container
            .read(sequenceFileServiceProvider)
            .parseFromMap(Map<String, dynamic>.from(raw));
      } catch (e) {
        return jsonBadRequest({
          'error': 'invalid_sequence',
          'message': 'The plan could not be read: $e',
        });
      }
      final databaseId = payload['databaseId'];
      if (databaseId is int) {
        incoming = incoming.copyWith(databaseId: databaseId);
      }
    }

    final editor = container.read(currentSequenceProvider.notifier);
    if (!editor.isEditableNow) {
      return jsonConflict({
        'error': 'sequence_editor_locked',
        'message':
            'A run holds the plan on this host. Stop it before changing '
            'the plan.',
      });
    }

    final current = container.read(currentSequenceProvider);
    final currentFingerprint = _editorFingerprint(current);
    final incomingFingerprint = _editorFingerprint(incoming);
    final replacesLocalEdits =
        editor.isDirty &&
        currentFingerprint != incomingFingerprint &&
        currentFingerprint != _lastPeerEditorFingerprint;
    editor.applyPeerEdit(incoming, dirty: isDirty);
    _lastPeerEditorFingerprint = incomingFingerprint;
    _logInfo(
      '[API] PUT /api/sequencer/editor-sequence: '
      '${incoming == null ? 'closed the plan' : 'opened "${incoming.name}"'}'
      '${replacesLocalEdits ? ' over unsaved edits made on this host' : ''}',
    );
    if (replacesLocalEdits) {
      container
          .read(uiNotificationProvider.notifier)
          .showWarning(
            'A remote client changed the plan, so the unsaved edits made '
            'here were replaced by its version.',
            title: 'Plan changed remotely',
          );
    }
    return jsonOk({'status': 'applied'});
  }

  String? _editorFingerprint(Sequence? sequence) {
    if (sequence == null) return null;
    try {
      return jsonEncode(
        container.read(sequenceFileServiceProvider).sequenceToMap(sequence),
      );
    } catch (e) {
      _logger.warning(
        'Could not compare the local and remote plans: $e',
        source: 'SequencerHandlers',
      );
      return null;
    }
  }

  /// Start the sequencer via the canonical [SequenceExecutor.start] path —
  /// never `backend.sequencerStart()` directly, which skips pre-flight
  /// validation, the session row, the sequence_runs row, the checkpoint timer,
  /// the disk-space watchdog and the session-lifecycle hooks.
  ///
  /// Validation errors come back as a structured 400 carrying the full issue
  /// list (no first-error truncation) so a remote dashboard can render the
  /// same pre-flight panel the desktop dialog does.
  Future<Response> _handleSequencerStart(Request request) async {
    _logInfo('[API] POST /api/sequencer/start');
    final payload = await readJsonObjectOrEmpty(request);
    final ignoreHistory =
        optionalBool(payload, 'ignoreUnavailableHistory') ?? false;
    final handoff = <int, SessionHandoffDecision>{};
    if (payload.containsKey('handoffDecisions')) {
      final choices = requireObject(payload, 'handoffDecisions');
      for (final entry in choices.entries) {
        final targetId = int.tryParse(entry.key);
        final decision = SessionHandoffDecision.values
            .where((value) => value.name == entry.value)
            .firstOrNull;
        if (targetId == null || targetId <= 0 || decision == null) {
          throw BadRequestError(
            field: 'handoffDecisions',
            expected: 'target_id_to_handoff_decision',
            message:
                'Each handoff choice must name a target and a valid decision.',
          );
        }
        handoff[targetId] = decision;
      }
    }
    final execution = container.read(sequenceExecutionStateProvider);
    if (container.read(sequenceLaunchInFlightProvider) || !execution.canStart) {
      return jsonConflict({
        'error': 'sequencer_busy',
        'message': 'A sequence is already running.',
      });
    }
    if (container.read(flatWizardProvider.notifier).isBusy ||
        container.read(isFlipInProgressProvider)) {
      return jsonConflict({
        'error': 'rig_busy',
        'message':
            'Finish or cancel the active flat capture or meridian flip first.',
      });
    }
    final sequenceId = container.read(currentSequenceProvider)?.databaseId;
    for (final entry in handoff.entries) {
      container
              .read(
                sessionHandoffDecisionProvider((
                  sequenceId: sequenceId,
                  targetId: entry.key,
                )).notifier,
              )
              .state =
          entry.value;
    }
    if (ignoreHistory) {
      container
              .read(sessionHandoffIgnoreUnavailableOnceProvider.notifier)
              .state =
          true;
    }
    final commandId = commandCorrelator?.beginCommand(
      operation: CommandOperation.sequencerStart,
    );
    // Editor sequences use the Dart executor and lifecycle hooks. Headless
    // sequences are validated by handleSequencerLoad before entering the native
    // executor, so this branch may start the already-loaded tree directly. The
    // editor shows a loaded tree as the app reads it; while it still does, the
    // loaded tree is what starts.
    final inEditor = container.read(currentSequenceProvider);
    final hasInEditorSequence =
        inEditor != null && !_editorHoldsLoadedWirePlan(inEditor);
    // A restored checkpoint is continued by the executor even when no tree
    // could be recovered into the editor: the native executor holds it.
    final continuesRestore = container
        .read(sequenceExecutorProvider)
        .hasRestoredCheckpoint;
    try {
      if (hasInEditorSequence || continuesRestore) {
        final executor = container.read(sequenceExecutorProvider);
        await executor.start();
      } else {
        _logInfo(
          '[API] POST /api/sequencer/start: no in-editor sequence; starting '
          'the natively-loaded sequence (headless load->start path)',
        );
        final backend = container.read(sequencerBackendProvider);
        // The rest is the executor's one launch for a loaded tree: settings
        // into the runtime config, the guider/dome/cover gate (the native
        // pre-flight cannot see those three, so this is the only gate they
        // have), the session and run rows, the event subscription, the start.
        final summary = _lastLoadedWire;
        if (summary == null) {
          _logInfo(
            '[API] POST /api/sequencer/start: no loaded-wire summary; the run '
            'gets no session or run row',
          );
        }
        await container
            .read(sequenceExecutorProvider)
            .startLoadedRun(
              label: summary == null
                  ? null
                  : LoadedRunLabel(
                      name: summary.name,
                      targetRaHours: summary.singleTargetRaHours,
                      targetDecDegrees: summary.singleTargetDecDegrees,
                      totalExposures: summary.totalExposures,
                    ),
              prepare: () async {
                // Configure the native executor only after acquiring the launch
                // latch. A competing request must never rewire an active run.
                await backend.sequencerSetSimulationMode(false);
                await _wireConnectedDevicesIntoNativeExecutor(backend);
                await _restoreNativeSavePath(backend);
              },
              admit: () async {
                final refusal = await _refuseUnassignableRoles();
                if (refusal != null) throw _StartRefused(refusal);
              },
            );
      }
    } on _StartRefused catch (e) {
      return e.response;
    } on RunConfigSeedFailed catch (e) {
      return _runConfigSeedRefusal(e.cause);
    } on SequenceValidationException catch (e) {
      _logInfo(
        '[API] POST /api/sequencer/start rejected: '
        '${e.result.errorCount} validation errors',
      );
      return jsonBadRequest(e.toJsonBody());
    } catch (raised) {
      // A refusal raised BY the native pre-flight, as opposed to a failure in
      // the setup calls before it. Only the former is operator-fixable.
      final nativeStartRefused = raised is NativeStartRefused;
      final error = raised is NativeStartRefused ? raised.cause : raised;
      // Pressing Start with nothing loaded is an ordinary operator mistake, not
      // a server fault. Every other sequencer verb (pause/resume/stop/skip)
      // already answers cleanly when idle; this one surfaced a 500.
      final isNoSequenceLoaded =
          error is bridge_api.SkotiqError_Refused &&
          error.kind == bridge_api.Refusal.noSequenceLoaded;
      if (isNoSequenceLoaded) {
        _logInfo(
          '[API] POST /api/sequencer/start rejected: no sequence loaded',
        );
        return jsonConflict({
          'error': 'no_sequence_loaded',
          'message':
              'No sequence is loaded. Load one first (POST /api/sequencer/load, '
              'or open a sequence in the editor) before starting.',
        });
      }
      if (nativeStartRefused) {
        return _nativeStartRefusal(error);
      }
      rethrow;
    } finally {
      if (ignoreHistory) {
        container
                .read(sessionHandoffIgnoreUnavailableOnceProvider.notifier)
                .state =
            false;
      }
    }
    publishHostMutationFromContainer(
      container,
      entityType: HostMutationEntity.sequencer,
      action: HostMutationAction.started,
    );
    return jsonOk({
      if (commandId != null) 'commandId': commandId,
      'status': 'started',
    });
  }

  /// Stop the sequencer via the canonical [SequenceExecutor.stop] path —
  /// never `backend.sequencerStop()` directly, which leaves the session row,
  /// run row and progress timers dangling.
  ///
  /// The wire contract accepts an optional `preserveCheckpoint` boolean,
  /// defaulting to `true` for parity with the desktop Stop button:
  /// operator-initiated stops keep the resume point. Callers that want a
  /// destructive reset-style stop pass `false`.
  Future<Response> _handleSequencerStop(Request request) async {
    _logInfo('[API] POST /api/sequencer/stop');
    bool preserveCheckpoint = true;
    final body = await request.readAsString();
    if (body.isNotEmpty) {
      Object? decoded;
      try {
        decoded = jsonDecode(body);
      } on FormatException {
        // Legacy clients post an empty / non-JSON body — we silently
        // fall back to the default so the wire contract stays
        // backward-compatible. Any caller intending to set the flag
        // must send a JSON object.
        decoded = null;
      }
      if (decoded is Map<String, dynamic>) {
        final raw = decoded['preserveCheckpoint'];
        if (raw is bool) {
          preserveCheckpoint = raw;
        } else if (raw != null) {
          throw BadRequestError(
            field: 'preserveCheckpoint',
            expected: 'boolean',
          );
        }
      }
    }
    // Shared stop/abort no-op contract — see [kWasRunningField]: a stop on an
    // idle sequencer must not report a run stopped.
    //
    // A failed status read still runs the stop: a stop that silently declines
    // to act is worse than a redundant one.
    //
    // The deny-list is [_kNoRunInFlightStates], shared with the pause/resume/
    // skip precondition so the two can never drift into answering different
    // things about the same rig. See that declaration for why it is a
    // deny-list of terminal states rather than an allow-list of active ones.
    var wasRunning = true;
    try {
      final status = await container
          .read(sequencerBackendProvider)
          .sequencerGetStatus();
      wasRunning = !_kNoRunInFlightStates.contains(status.state.toLowerCase());
    } catch (error) {
      _logInfo(
        'sequencer stop precondition check skipped: status read failed ($error)',
      );
    }

    final commandId = commandCorrelator?.beginCommand(
      operation: CommandOperation.sequencerStop,
    );
    final executor = container.read(sequenceExecutorProvider);
    final stopped = executor.stop(preserveCheckpoint: preserveCheckpoint);
    void published() => publishHostMutationFromContainer(
      container,
      entityType: HostMutationEntity.sequencer,
      action: HostMutationAction.stopped,
    );
    if (!wasRunning) {
      await stopped;
      published();
      return jsonOk({
        if (commandId != null) 'commandId': commandId,
        'status': 'stopped',
        'preserveCheckpoint': preserveCheckpoint,
        kWasRunningField: false,
        'message': 'No sequence was running; nothing to stop.',
      });
    }
    // The run's stopping phase (an exposure's abort, the shutdown steps a dawn
    // park started) can take minutes. The caller is answered now and follows
    // the run's state; a stop that fails leaves the run `stopFailed`, which
    // status and the run record show.
    unawaited(
      stopped.then(
        (_) => published(),
        onError: (Object error, StackTrace stackTrace) => _logger.error(
          'Stop did not complete: $error\n$stackTrace',
          source: 'SequencerHandlers',
        ),
      ),
    );
    return jsonOk({
      if (commandId != null) 'commandId': commandId,
      'status': 'stopping',
      'preserveCheckpoint': preserveCheckpoint,
      kWasRunningField: true,
    });
  }

  /// Refuse pause/resume/skip unless a run is actually in flight, and refuse
  /// before anything is forwarded to the backend.
  ///
  /// Why this is NOT the stop contract above: safing an already-safe rig
  /// changes nothing, so stop answers 200 with `wasRunning: false`. Pause and
  /// resume DO change something. Posted at a cancelled run, the pause reached
  /// the executor and its `paused` landed in the host's `SequenceProgress`,
  /// so `/api/sequencer/status` went on reporting `cancelled` while
  /// `/api/run-watch/snapshot` reported `progress.state: paused` — and the
  /// phone rendered a paused night that survived every reload (measured: a
  /// resume posted the same way repainted the badge a green `running` over a
  /// run that had ended 40 s earlier). The only way the state cannot be
  /// overwritten is for the command never to be sent.
  ///
  /// The status read is a hard precondition here rather than the optional
  /// check stop makes, for the same reason: a stop that cannot read the state
  /// is still worth running, a pause is not. An unreadable state is answered
  /// as an unreadable state — 503 with the reason, and no `wasRunning`
  /// verdict, because this host has not earned one.
  ///
  /// With [refusedWhileHeld] a run a manual action holds is refused too
  /// ([_runHeldByAction]), before a command is registered for it.
  Future<void> _requireRunInFlight(
    String verb, {
    bool refusedWhileHeld = false,
  }) async {
    final String state;
    final bool held;
    try {
      final status = await container
          .read(sequencerBackendProvider)
          .sequencerGetStatus();
      state = status.state.toLowerCase();
      held = status.heldByAction;
    } catch (error, stackTrace) {
      throw HandlerFailure(
        code: 'sequencer_state_unreadable',
        message:
            'Cannot $verb: the sequencer state could not be read, so this '
            'host cannot tell whether a run is in flight.',
        statusCode: 503,
        cause: error,
        stackTrace: stackTrace,
      );
    }
    if (!_kNoRunInFlightStates.contains(state)) {
      if (refusedWhileHeld && held) throw _runHeldByAction(verb);
      return;
    }
    throw HandlerFailure(
      code: ApiErrorCodes.sequencerNotRunning,
      message: 'No sequence is running; nothing to $verb.',
      statusCode: 409,
      // The did-anything-happen verdict stop already carries, in the same
      // field name, so one client check covers every control.
      details: {kWasRunningField: false, 'state': state},
    );
  }

  /// A manual action holds the run paused, and this [verb] is not its
  /// release: the run stays as it is.
  HandlerFailure _runHeldByAction(String verb, [Object? cause]) =>
      HandlerFailure(
        code: ApiErrorCodes.runHeldByAction,
        message:
            'Cannot $verb: a manual action holds the run paused; it resumes '
            'the run when it finishes.',
        statusCode: 409,
        cause: cause,
        details: {kWasRunningField: true},
      );

  /// A manual action's release found another pause holding the run: the
  /// hold is released and the run stays paused under [pausedBy].
  HandlerFailure _runStillPaused(RunStillPaused stillPaused) => HandlerFailure(
    code: ApiErrorCodes.runStillPaused,
    message:
        'The hold was released, and the run is still paused: '
        '${stillPaused.pausedBy}.',
    statusCode: 409,
    cause: stillPaused,
    details: {
      RunHoldFields.pausedBy: stillPaused.pausedBy,
      kWasRunningField: true,
    },
  );

  /// Run [command], answering the executor's refusal of a held run as
  /// [_runHeldByAction] and a release whose run stays paused as
  /// [_runStillPaused].
  Future<T> _unlessHeld<T>(String verb, Future<T> Function() command) async {
    try {
      return await command();
    } on bridge_api.SkotiqError_Refused catch (error) {
      if (error.kind != bridge_api.Refusal.runHeldByAction) rethrow;
      throw _runHeldByAction(verb, error);
    } on RunStillPaused catch (stillPaused) {
      throw _runStillPaused(stillPaused);
    }
  }

  /// A body of `{"forAction": true}` is a manual action's hold
  /// ([SequencerBackend.sequencerHoldForAction]), taken in the caller's name:
  /// it pauses a running run or holds a paused one.
  Future<Response> _handleSequencerPause(Request request) async {
    _logInfo('[API] POST /api/sequencer/pause');
    final body = await readJsonObjectOrEmpty(request);
    final forAction = optionalBool(body, RunHoldFields.forAction);
    final origin = optionalString(body, RunHoldFields.origin, maxLength: 200);
    await _requireRunInFlight('pause');
    final commandId = commandCorrelator?.beginCommand(
      operation: CommandOperation.sequencerPause,
    );
    final backend = container.read(sequencerBackendProvider);
    if (forAction == true) {
      await _unlessHeld(
        'pause',
        () => backend.sequencerHoldForAction(
          holder: actionHolderFor(authIdentityFrom(request)),
        ),
      );
    } else {
      await backend.sequencerPause(origin: origin);
    }
    publishHostMutationFromContainer(
      container,
      entityType: HostMutationEntity.sequencer,
      action: HostMutationAction.paused,
    );
    return jsonOk({
      if (commandId != null) 'commandId': commandId,
      'status': 'paused',
      kWasRunningField: true,
    });
  }

  /// A body of `{"releasesHold": true}` is the end of the caller's manual
  /// action: it ends the caller's hold, and the run resumes when the hold is
  /// what paused it. `status` is `resumed`, or `released` when the run was
  /// left as it was.
  Future<Response> _handleSequencerResume(Request request) async {
    _logInfo('[API] POST /api/sequencer/resume');
    final releasesHold = optionalBool(
      await readJsonObjectOrEmpty(request),
      RunHoldFields.releasesHold,
    );
    await _requireRunInFlight('resume', refusedWhileHeld: releasesHold != true);
    final commandId = commandCorrelator?.beginCommand(
      operation: CommandOperation.sequencerResume,
    );
    final backend = container.read(sequencerBackendProvider);
    final resumed = await _unlessHeld(
      'resume',
      () async => releasesHold == true
          ? backend.sequencerEndActionHold(
              holder: actionHolderFor(authIdentityFrom(request)),
            )
          : backend.sequencerResume().then((_) => true),
    );
    if (resumed) {
      publishHostMutationFromContainer(
        container,
        entityType: HostMutationEntity.sequencer,
        action: HostMutationAction.resumed,
      );
    }
    return jsonOk({
      if (commandId != null) 'commandId': commandId,
      RunHoldFields.status: resumed
          ? RunHoldFields.resumed
          : RunHoldFields.released,
      kWasRunningField: true,
    });
  }

  Future<Response> _handleSequencerSkip(Request request) async {
    _logInfo('[API] POST /api/sequencer/skip');
    await _requireRunInFlight('skip', refusedWhileHeld: true);
    final commandId = commandCorrelator?.beginCommand(
      operation: CommandOperation.sequencerSkip,
    );
    final backend = container.read(sequencerBackendProvider);
    await _unlessHeld('skip', backend.sequencerSkip);
    return jsonOk({
      if (commandId != null) 'commandId': commandId,
      'status': 'skipped',
      kWasRunningField: true,
    });
  }

  /// End the caller's manual-action hold without resuming the run.
  Future<Response> _handleSequencerReleaseActionHold(Request request) async {
    _logInfo('[API] POST /api/sequencer/action-hold/release');
    final released = await container
        .read(sequencerBackendProvider)
        .sequencerReleaseActionHold(
          holder: actionHolderFor(authIdentityFrom(request)),
        );
    return jsonOk({RunHoldFields.releasedHold: released});
  }

  /// Jump the executor forward to a specific node by id.
  ///
  /// The sequencer tree lets the operator pick a node and skip directly to
  /// it. The Dart NetworkBackend POSTs here; the FRB
  /// binding marks every preceding sibling Skipped so the executor's next
  /// tree-walk lands on `nodeId`. Empty/missing `nodeId` is a structured 400.
  Future<Response> _handleSequencerSkipToNode(Request request) async {
    _logInfo('[API] POST /api/sequencer/skip-to-node');
    final payload = await readJsonObject(request);
    final nodeId = requireString(payload, 'nodeId');

    final backend = container.read(sequencerBackendProvider);
    await _unlessHeld('skip', () => backend.sequencerSkipToNode(nodeId));
    return jsonOk({'status': 'skipped', 'nodeId': nodeId});
  }

  Future<Response> _handleSequencerPluginNodeFinished(Request request) async {
    _logInfo('[API] POST /api/sequencer/plugin-node-finished');
    final payload = await readJsonObject(request);
    final backend = container.read(sequencerBackendProvider);
    await backend.sequencerPluginNodeFinished(
      nodeId: requireString(payload, 'nodeId'),
      success: requireBool(payload, 'success'),
      message: optionalString(payload, 'message'),
      structuredDetailJson: optionalString(payload, 'structuredDetailJson'),
    );
    return jsonOk({'status': 'ok'});
  }

  Future<Response> _handleSequencerReset(Request request) async {
    _logInfo('[API] POST /api/sequencer/reset');
    // The executor's reset stops a live run, clears a restored checkpoint
    // and calls sequencerReset. Calling sequencerReset again here would
    // reset the native executor twice.
    await container.read(sequenceExecutorProvider).reset();
    final backend = container.read(sequencerBackendProvider);

    // Also close a durable session that no run owns any more.
    //
    // Reset clears the executor, but not the `imaging_sessions` row: a run that
    // failed early leaves its row `active`, and every later start is refused
    // with "Imaging session N is already active". Only abort the session when
    // the executor is genuinely idle, so this can never tear down a live run.
    int? abortedSessionId;
    try {
      final status = await backend.sequencerGetStatus();
      final running =
          status.state.toLowerCase() == 'running' ||
          status.state.toLowerCase() == 'paused';
      // Prefer the in-memory id, but fall back to the DAO: after an app
      // restart the orphaned row survives in `imaging_sessions` while the
      // in-memory `dbSessionId` is null, which is exactly the wedged state a
      // user hits the morning after a failed run.
      var sessionId = container.read(sessionStateProvider).dbSessionId;
      if (sessionId == null) {
        final active = await container
            .read(databaseProvider)
            .sessionsDao
            .getActiveSessions();
        sessionId = active.isEmpty ? null : active.first.id;
      }
      if (!running && sessionId != null) {
        await container
            .read(sessionServiceProvider)
            .markSessionAborted(sessionId);
        abortedSessionId = sessionId;
        _logInfo(
          '[API] sequencer reset closed stale imaging session $sessionId',
        );
      }
    } catch (e) {
      // Never fail the reset itself over session bookkeeping — reset is the
      // recovery path and must always succeed.
      _logger.warning(
        'Sequencer reset could not close the stale session: $e',
        source: 'SequencerHandlers',
      );
    }

    return jsonOk({
      'status': 'reset',
      'checkpointCleared': true,
      if (abortedSessionId != null) 'closedSessionId': abortedSessionId,
    });
  }

  /// Load a native-wire sequence into the executor.
  ///
  /// This is the headless path into the native executor, so wire validation
  /// must reject unset target coordinates before the tree is loaded.
  Future<Response> _handleSequencerLoad(Request request) async {
    _logInfo('[API] POST /api/sequencer/load');
    final payload = await readJsonObject(request);
    final json = requireString(payload, 'json');

    // Drop the previous load's summary FIRST. A load that is then rejected —
    // by the wire validator or by the native deserializer — must not leave the
    // last successful sequence's name and targets behind for the next start to
    // label a run with — a `load` that fails on a missing field followed by a
    // `start` would open a session named after the previous sequence.
    _lastLoadedWire = null;
    _forgetLoadedWirePlan();

    final rejection = _rejectInvalidWireSequence(json);
    if (rejection != null) return rejection;

    final backend = container.read(sequencerBackendProvider);
    await backend.sequencerLoadJson(
      withFlatCalibrationAttempts(
        json,
        container
                .read(appSettingsProvider)
                .valueOrNull
                ?.flatCalibrationAttempts ??
            20,
      ),
    );
    // Keep what the start path needs to open a session row. The native
    // executor owns the tree from here on and exposes no way to ask it for the
    // sequence name or its targets, so if this is dropped the headless run has
    // nothing to label a session with. See `SequenceExecutor.startLoadedRun`.
    _lastLoadedWire = _WireSequenceSummary.parse(
      json,
      onError: (error) => _logWarning(
        '[API] POST /api/sequencer/load: could not summarize the loaded wire '
        'sequence ($error). The native executor holds it and the run may '
        'proceed, but it will open no imaging_sessions row and the '
        'guider/dome/cover pre-flight has no role list to check.',
      ),
    );
    _showLoadedWirePlan(json);
    return jsonOk({'status': 'loaded'});
  }

  /// Put the plan just loaded into the native executor in the editor, so the
  /// Sequencer, Tonight and linked clients show it. The load has already
  /// succeeded, so a plan the app cannot read or an editor a run holds only
  /// leaves the editor as it was.
  void _showLoadedWirePlan(String wireJson) {
    final Sequence plan;
    try {
      plan = NativePlanReader(
        container.read(sequenceFileServiceProvider),
      ).read(wireJson, now: container.read(clockProvider).nowUtc());
    } catch (e) {
      _logWarning(
        '[API] POST /api/sequencer/load: the app could not read the loaded '
        'plan ($e). The native executor holds it and can run it; the '
        'Sequencer does not show it.',
      );
      return;
    }
    final editor = container.read(currentSequenceProvider.notifier);
    if (!editor.isEditableNow) {
      _logWarning(
        '[API] POST /api/sequencer/load: a run holds the editor, so the '
        'loaded plan is not shown in it.',
      );
      return;
    }
    final replacesLocalEdits = editor.isDirty;
    editor.applyPeerEdit(plan, dirty: false);
    final fingerprint = _editorFingerprint(
      container.read(currentSequenceProvider),
    );
    if (fingerprint == null) return;
    _loadedWirePlanFingerprint = fingerprint;
    _loadedWirePlanWatch = container.listen<Sequence?>(
      currentSequenceProvider,
      (_, next) {
        if (next == null || !_editorHoldsLoadedWirePlan(next)) {
          _forgetLoadedWirePlan();
        }
      },
    );
    _logInfo(
      '[API] POST /api/sequencer/load: "${plan.name}" is open in the editor',
    );
    if (replacesLocalEdits) {
      container
          .read(uiNotificationProvider.notifier)
          .showWarning(
            'A plan loaded over the API replaced the unsaved edits made '
            'here.',
            title: 'Plan loaded remotely',
          );
    }
  }

  bool _editorHoldsLoadedWirePlan(Sequence sequence) {
    final loaded = _loadedWirePlanFingerprint;
    return loaded != null && _editorFingerprint(sequence) == loaded;
  }

  void _forgetLoadedWirePlan() {
    _loadedWirePlanWatch?.close();
    _loadedWirePlanWatch = null;
    _loadedWirePlanFingerprint = null;
  }

  /// Load a persisted sequence through the canonical Dart editor and start it.
  ///
  /// Database DTOs do not share Rust's `SequenceDefinition` schema, so saved
  /// sequences must be hydrated and serialized on the host. This also keeps
  /// validation, sessions, runtime settings, and checkpoints on the same
  /// lifecycle path as a desktop-initiated run.
  Future<Response> _handleSequencerLoadAndStart(Request request) async {
    _logInfo('[API] POST /api/sequencer/load-and-start');
    final payload = await readJsonObject(request);
    final sequenceId = requireInt(payload, 'sequenceId');
    if (sequenceId < 1) {
      throw BadRequestError(
        field: 'sequenceId',
        expected: 'positive integer',
        message: 'sequenceId must be a positive integer',
      );
    }

    final sequence = await container
        .read(sequenceRepositoryProvider)
        .loadSequence(sequenceId);
    if (sequence == null) {
      return jsonNotFound({
        'error': 'sequence_not_found',
        'message': 'Sequence $sequenceId was not found.',
      });
    }

    final editor = container.read(currentSequenceProvider.notifier);
    try {
      editor.loadCopyForEditing(sequence);
    } on UnsavedChangesException catch (e) {
      return jsonConflict({
        'error': 'unsaved_sequence_changes',
        'message': e.message,
      });
    } on SequenceLockedException catch (e) {
      return jsonConflict({
        'error': 'sequence_editor_locked',
        'message': e.message,
      });
    }

    final commandId = commandCorrelator?.beginCommand(
      operation: CommandOperation.sequencerLoadAndStart,
    );
    try {
      await container.read(sequenceExecutorProvider).start();
    } on SequenceValidationException catch (e) {
      return jsonBadRequest(e.toJsonBody());
    } on ActiveImagingSessionException catch (e) {
      // A run that failed on its first frame can leave its durable session row
      // `active`, and every later start is then refused. A stale active row
      // answers 409 naming the recovery — the shape `analytics_handlers` uses
      // for this exception — not a 500 that reads as a host crash and tells
      // the caller nothing about the way out.
      return jsonConflict({
        'error': 'active_session_exists',
        'message':
            '$e. Reset the sequencer (POST /api/sequencer/reset) to '
            'close the stale session before starting a new run.',
        'activeSessionId': e.sessionId,
      });
    }

    publishHostMutationFromContainer(
      container,
      entityType: HostMutationEntity.sequencer,
      action: HostMutationAction.started,
    );
    return jsonOk({
      if (commandId != null) 'commandId': commandId,
      'status': 'started',
      'sequenceId': sequenceId,
    });
  }
}

/// [wireJson] with every `FlatWizard` step that names no attempt limit given
/// the host's "Exposure calibration attempts" setting, so a flat step in a
/// loaded sequence obeys the same limit as the Flat Wizard. A step that sets
/// its own `max_iterations` keeps it. JSON that will not decode is returned
/// unchanged for the native loader to reject with its own error.
String withFlatCalibrationAttempts(String wireJson, int attempts) {
  final Object? decoded;
  try {
    decoded = jsonDecode(wireJson);
  } on FormatException {
    return wireJson;
  }
  var changed = false;
  void visit(Object? node) {
    if (node is Map) {
      final flat = node['FlatWizard'];
      if (flat is Map && !flat.containsKey('max_iterations')) {
        flat['max_iterations'] = attempts;
        changed = true;
      }
      for (final value in node.values) {
        visit(value);
      }
    } else if (node is List) {
      for (final value in node) {
        visit(value);
      }
    }
  }

  visit(decoded);
  return changed ? jsonEncode(decoded) : wireJson;
}
