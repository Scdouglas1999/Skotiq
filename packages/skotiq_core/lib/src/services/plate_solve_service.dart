// ignore_for_file: unused_local_variable

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import '../backend/skotiq_backend.dart';
import '../errors/error_text.dart';
import '../models/imaging/plate_solve_wire.dart';
import '../models/plate_solver.dart' as ps_model;
import '../settings/app_settings_state.g.dart';
import '../utils/async_scope.dart';
import '../utils/logging_service.dart';
import 'unattended_solve_gate.dart';

final _kEmptyCoeffs = Float64List(0);

/// Frame outcomes [PlateSolveService] remembers for a late request of the
/// same frame.
const int _rememberedFrameOutcomes = 4;

/// Thrown by `PlateSolveService.solveWithFallback()` when no plate solver
/// is reachable on disk. The settings UI catches this to render the
/// `PlateSolverRequiredBanner` rather than treating it as a generic error.
class SolverNotAvailableError implements Exception {
  final String message;
  const SolverNotAvailableError(this.message);

  @override
  String toString() => 'SolverNotAvailableError: $message';
}

/// Thrown by the solves the app makes on its own ([PlateSolveService.solveInBackground],
/// [PlateSolveService.solveForAnnotation]) for a frame it chose not to solve:
/// too few stars, or recent frames failed and this one is skipped. [reason]
/// is the sentence the frame shows.
class PlateSolveSkipped implements Exception {
  const PlateSolveSkipped(this.reason);
  final String reason;

  @override
  String toString() => 'PlateSolveSkipped: $reason';
}

/// What one solve is told. Which solver runs, and where it is installed, is the
/// host's persisted choice (`PlateSolverPreference`), read by the native side.
class PlateSolverConfig {
  final int timeoutSeconds;
  final double? searchRadius; // degrees
  final double? hintRa; // hours
  final double? hintDec; // degrees

  const PlateSolverConfig({
    this.timeoutSeconds = 60,
    this.searchRadius,
    this.hintRa,
    this.hintDec,
  });
}

/// What a [PlateSolveService] reads and writes: the shared solve state, the
/// logger and the app settings, each as it is when the service reads it.
class PlateSolveReaders {
  const PlateSolveReaders({
    required this.state,
    required this.setState,
    required this.clearState,
    required this.logger,
    required this.appSettings,
    this.knownPosition,
  });

  final PlateSolveState Function() state;
  final void Function(PlateSolveState state) setState;

  /// Resets the solve state when the service is retired, after its container
  /// can no longer be read.
  final void Function() clearState;
  final LoggingService Function() logger;

  /// The app settings, or null while they load.
  final AppSettingsState? Function() appSettings;

  /// The best known position of the field, as (RA hours, Dec degrees): the
  /// mount's report, else the target's, else the last solve's. Null when
  /// none is known.
  final (double, double)? Function()? knownPosition;
}

class PlateSolveService {
  final PlateSolveReaders _io;
  final Future<void> Function(String imagePath, PlateSolveResult result)?
  _keepWithFrameRecord;
  final AsyncScope<SkotiqBackend> _host;
  bool _solveInFlight = false;
  Completer<void>? _solveFinished;

  /// Completes when the background solve running now ends, whatever its
  /// outcome (see [solveInBackground]); null when none runs.
  Completer<void>? _backgroundFinished;

  /// The newest background-lane solve of each frame, waiting or running.
  final Map<String, _LaneSolve> _laneByFrame = {};

  /// Outcomes of the last few frame-keyed lane solves, so a request for the
  /// same frame that arrives after its solve ended takes that outcome.
  final Map<(String, Object), _LaneSolve> _finishedByFrame = {};

  /// Which frames the background and annotation solves skip.
  final UnattendedSolveGate _gate = UnattendedSolveGate();

  /// [keepWithFrame] writes a successful solve to the record of the frame it
  /// solved; the provider passes the frame-record writer.
  /// [host] says whether this service's backend still answers for the app.
  PlateSolveService(
    this._io, {
    required AsyncScope<SkotiqBackend> host,
    Future<void> Function(String imagePath, PlateSolveResult result)?
    keepWithFrame,
  }) : _keepWithFrameRecord = keepWithFrame,
       _host = host;

  /// Solve an image using the backend (works for both local and remote).
  ///
  /// Every solve — manual, framing, centering, or an unattended sequencer
  /// step — flows through here, so this is the single choke point where the
  /// outcome is recorded: [plateSolveStateProvider] is updated (so any UI can
  /// reflect "solving…" / last result) and the result is logged. The log line
  /// is the one place an unattended sequence's plate-solve outcome surfaces to
  /// the operator, who otherwise only saw a node flip green/red.
  Future<PlateSolveResult> solve(String imagePath, PlateSolverConfig config) {
    return _runExclusiveSolve(imagePath, () => _runSolve(imagePath, config));
  }

  Future<PlateSolveResult> _runExclusiveSolve(
    String imagePath,
    Future<PlateSolveResult> Function() operation,
  ) async {
    // A background solve of the frame on screen never turns an operator's
    // solve away: the operator's waits for it to finish, which is one solve
    // at most because the background queue keeps only the newest frame.
    while (_backgroundFinished != null) {
      await _backgroundFinished!.future;
    }
    if (_solveInFlight) {
      return _failureResult(
        'Another plate solve is already running. Wait for it to finish before '
        'starting a new solve.',
      );
    }

    _solveInFlight = true;
    final finished = _solveFinished = Completer<void>();
    try {
      _io.setState(
        _io.state().copyWith(isSolving: true, currentImage: imagePath),
      );
      final result = await operation();
      if (_hasAuthority) {
        _announceSolveResult(imagePath, result);
        if (result.success) await _keepWithFrame(imagePath, result);
      }
      return result;
    } finally {
      // Detection/configuration/backend errors can throw before a result
      // exists. Always release both the UI state and the process-local gate.
      try {
        if (_hasAuthority) {
          final state = _io.state();
          if (state.isSolving) {
            _io.setState(state.copyWith(isSolving: false));
          }
        }
      } finally {
        _solveInFlight = false;
        finished.complete();
      }
    }
  }

  bool get _hasAuthority => _host.isCurrent;

  /// Writes a successful solve to the `captured_images` row of the frame at
  /// [imagePath], when it has one, so the host's record of a frame carries
  /// every solve made of it, whoever asked. Never fails the solve.
  Future<void> _keepWithFrame(String imagePath, PlateSolveResult result) async {
    final keep = _keepWithFrameRecord;
    if (keep == null) return;
    try {
      await keep(imagePath, result);
    } catch (e) {
      _io.logger().warning(
        'Could not keep the solve of $imagePath with its frame record: $e',
        source: 'PlateSolveService',
      );
    }
  }

  void retire() {
    _solveInFlight = false;
    _io.clearState();
  }

  Future<PlateSolveResult> _runSolve(
    String imagePath,
    PlateSolverConfig config,
  ) async {
    // A blind solve is only the backup: a solve with no position of its own
    // searches around the best known one first, and the native solver goes
    // blind only when that search fails.
    var (hintRa, hintDec) = (config.hintRa, config.hintDec);
    if (hintRa == null || hintDec == null) {
      final known = _io.knownPosition?.call();
      (hintRa, hintDec) = (known?.$1, known?.$2);
    }
    try {
      // Use backend's plateSolve - works for both local (FFI) and remote (Network)
      return await _host.value.plateSolve(
        imagePath: imagePath,
        // PlateSolverConfig is app-canonical HOURS; the native bridge and
        // sequencer DeviceOps contract take solver hints in DEGREES.
        ra: hintRa == null ? null : hintRa * 15.0,
        dec: hintDec,
        searchRadiusDegrees: config.searchRadius,
        timeoutSeconds: config.timeoutSeconds,
      );
    } catch (e) {
      // The native solver's own answer is the one shown.
      return _failureResult('Plate solve failed: ${userFacingError(e)}');
    }
  }

  /// Every failed solve returns the same shape: zeroed astrometry, empty SIP
  /// coefficients, and the reason in [error]. Building it here keeps the 25
  /// fields in one place, so a new field on `PlateSolveResult` cannot be
  /// half-populated on some failure paths and not others.
  PlateSolveResult _failureResult(String error) {
    return PlateSolveResult(
      success: false,
      ra: 0,
      dec: 0,
      pixelScale: 0,
      rotation: 0,
      fieldWidth: 0,
      fieldHeight: 0,
      solveTimeSecs: 0,
      error: error,
      cd11: 0,
      cd12: 0,
      cd21: 0,
      cd22: 0,
      sipAOrder: 0,
      sipBOrder: 0,
      sipACoeffs: _kEmptyCoeffs,
      sipBCoeffs: _kEmptyCoeffs,
      sipApOrder: 0,
      sipBpOrder: 0,
      sipApCoeffs: _kEmptyCoeffs,
      sipBpCoeffs: _kEmptyCoeffs,
    );
  }

  /// Record the outcome of a solve: update the shared state provider and emit
  /// a log line so the result is visible app-wide (activity log) even when the
  /// caller is an unattended sequence with no inline UI of its own.
  void _announceSolveResult(String imagePath, PlateSolveResult result) {
    final state = _io.state();
    // A linked client can already hold this outcome from the host's broadcast
    // of the same solve; keeping that object stops identity-keyed listeners
    // from recording one solve twice.
    final previous = state.lastResult;
    final kept = previous != null && samePlateSolveOutcome(previous, result)
        ? previous
        : result;
    _io.setState(state.copyWith(isSolving: false, lastResult: kept));
    _logSolveResult(result);
  }

  /// [quiet] logs a failure at debug level: the gate already said, once, that
  /// frames keep failing.
  void _logSolveResult(
    PlateSolveResult result, {
    String prefix = '',
    bool quiet = false,
  }) {
    final logging = _io.logger();
    if (result.success) {
      // `PlateSolveResult.ra` is in DEGREES on every solve path (FFI and
      // network host), so log it as degrees.
      logging.info(
        '${prefix}Plate solve succeeded: RA ${result.ra.toStringAsFixed(4)}° '
        'Dec ${result.dec.toStringAsFixed(4)}° · '
        'scale ${result.pixelScale.toStringAsFixed(2)}"/px · '
        'rot ${result.rotation.toStringAsFixed(1)}° · '
        '${result.solveTimeSecs.toStringAsFixed(1)}s',
        source: 'PlateSolveService',
      );
    } else if (quiet) {
      logging.debug(
        '${prefix}Plate solve failed: ${result.error ?? 'unknown error'}',
        source: 'PlateSolveService',
      );
    } else {
      logging.warning(
        '${prefix}Plate solve failed: ${result.error ?? 'unknown error'}',
        source: 'PlateSolveService',
      );
    }
  }

  /// Probe disk for installed solvers + ASTAP catalog. Returns a snapshot
  /// the UI can render directly.
  ///
  /// Routed through the imaging backend so it runs against the machine that
  /// owns the solver binaries: locally on the host (FFI), and on the HOST
  /// (over HTTP) when this is a remote phone client. A phone that probes its
  /// own (empty) filesystem instead shows a false "Set up plate solver"
  /// banner. The host-side detection ultimately calls the Rust
  /// `api_platesolve_detect` so platform-specific path enumeration stays in
  /// one place (`platesolve/src/paths.rs`).
  Future<ps_model.PlateSolverDetection> detect() async {
    final logging = _io.logger();
    try {
      return await _host.value.detectPlateSolvers();
    } catch (e) {
      logging.error(
        'plate-solver detection failed: $e',
        source: 'PlateSolveService',
      );
      rethrow;
    }
  }

  /// Run the given solver binary's `--help` to confirm the install is
  /// healthy. Surfaces the version banner so the settings UI can display
  /// "ASTAP 2024.05.10" alongside the path.
  ///
  /// Routed through the backend so a remote phone verifies the binary on the
  /// HOST (where the path is meaningful), not on the phone.
  Future<ps_model.PlateSolverInfo> verify(String executablePath) async {
    final logging = _io.logger();
    try {
      return await _host.value.verifyPlateSolver(executablePath);
    } catch (e) {
      logging.warning(
        'plate-solver verify failed for $executablePath: $e',
        source: 'PlateSolveService',
      );
      rethrow;
    }
  }

  /// Load persisted plate-solver UX configuration. Falls back to defaults
  /// when no `platesolver.json` exists yet.
  ///
  /// Routed through the backend so the phone reads the HOST's persisted
  /// config rather than its own.
  Future<ps_model.PlateSolverPreference> getConfig() async {
    return _host.value.getPlateSolverConfig();
  }

  /// Persist plate-solver UX configuration. Invalidates the solver-
  /// availability cache so the next `is_solver_available` call
  /// re-probes the filesystem with the new paths.
  ///
  /// Routed through the backend so the phone writes config to the HOST (the
  /// machine that actually runs the solver), not to the phone.
  Future<void> setConfig(ps_model.PlateSolverPreference pref) async {
    await _host.value.setPlateSolverConfig(pref);
  }

  /// Validate the selected solver before callers capture an image or move
  /// hardware. Centering uses this preflight so a missing executable/catalog
  /// fails immediately instead of wasting a camera exposure first.
  Future<void> ensureSolverAvailable() async {
    final detection = await detect();
    final pref = await getConfig();
    _validateSolverAvailability(detection, pref);
  }

  void _validateSolverAvailability(
    ps_model.PlateSolverDetection detection,
    ps_model.PlateSolverPreference pref,
  ) {
    switch (pref.choice) {
      case ps_model.PlateSolverChoice.astap:
        if (!detection.astapReady) {
          throw const SolverNotAvailableError(
            'ASTAP is selected but its executable or star catalog is not '
            'configured. Configure it in Settings > Plate solving.',
          );
        }
        return;
      case ps_model.PlateSolverChoice.astrometry:
        if (detection.astrometryPath == null) {
          throw const SolverNotAvailableError(
            'Astrometry.net is selected but not installed. Configure it in '
            'Settings > Plate solving.',
          );
        }
        return;
      case ps_model.PlateSolverChoice.auto:
        if (!detection.hasAnySolver) {
          throw const SolverNotAvailableError(
            'No usable plate solver configured. Set one up in Settings > Plate '
            'solving.',
          );
        }
        return;
    }
  }

  /// Solve a frame for its catalog annotation, as part of the background
  /// solve of the same frame: one solve answers both, whichever asks first,
  /// and the frame is skipped as [solveInBackground] skips it. [frame]
  /// identifies the frame (its capture time): live-view frames reuse one
  /// file, so a path alone cannot. Returns null when [isCurrent] says the
  /// frame was replaced before the solve could start.
  ///
  /// Throws [PlateSolveSkipped] for a frame that is not solved, and
  /// [SolverNotAvailableError] when no solver is set up.
  Future<PlateSolveResult?> solveForAnnotation({
    required String imagePath,
    required Object frame,
    required bool Function() isCurrent,
    int? starCount,
    double? hintRaHours,
    double? hintDecDegrees,
  }) => _solveInLane(
    _LaneSolve(
      imagePath,
      forScience: false,
      frame: frame,
      starCount: starCount,
      hintRaHours: hintRaHours,
      hintDecDegrees: hintDecDegrees,
    ),
    isCurrent: isCurrent,
  );

  /// Solve once every other solve has finished, instead of being turned away
  /// as [solveWithFallback] turns away a second solve. The result shows as the
  /// latest solve and is kept with the frame's record, as an operator's is.
  /// Returns null when [isCurrent] says the request is no longer wanted.
  Future<PlateSolveResult?> solveWhenIdle({
    required String imagePath,
    required bool Function() isCurrent,
    double? hintRaHours,
    double? hintDecDegrees,
  }) async {
    // Both gates are checked again after each wait, and the solve is claimed
    // before the next await, so two waiters woken together never collide.
    while (_solveInFlight || _backgroundFinished != null) {
      await (_solveInFlight ? _solveFinished : _backgroundFinished)?.future;
      if (!_hasAuthority || !isCurrent()) return null;
    }
    if (!_hasAuthority || !isCurrent()) return null;
    return solveWithFallback(
      imagePath: imagePath,
      hintRaHours: hintRaHours,
      hintDecDegrees: hintDecDegrees,
    );
  }

  /// Solve the frame on screen in the background, so its overlays and its
  /// "Solved" readout need no button press.
  ///
  /// Unlike [solve] it neither shows as the operator's solve in
  /// [plateSolveStateProvider] nor competes with one: it waits while an
  /// operator's solve runs, and an operator's solve that arrives while it
  /// runs waits for it (see [_runExclusiveSolve]). The solver itself runs out
  /// of process (ASTAP or astrometry.net, under the native solve gate), so
  /// nothing here blocks the UI isolate. Returns null when [isCurrent] says
  /// the frame was replaced before the solve could start.
  ///
  /// A science solve of the same frame waiting or running at the same time
  /// is the same solve (see [solveForScience]), and so is the annotation
  /// solve of the same [frame] (see [solveForAnnotation]).
  ///
  /// A frame whose [starCount] is below [kMinStarsToSolve] is not solved, and
  /// after [kFailuresBeforeBackoff] failed frames in a row only every few
  /// frames is tried until one solves; each is said once in the log, and the
  /// skipped frame throws [PlateSolveSkipped].
  ///
  /// Throws [SolverNotAvailableError] when no solver is set up.
  Future<PlateSolveResult?> solveInBackground({
    required String imagePath,
    required bool Function() isCurrent,
    Object? frame,
    int? starCount,
    double? hintRaHours,
    double? hintDecDegrees,
  }) => _solveInLane(
    _LaneSolve(
      imagePath,
      forScience: false,
      frame: frame,
      starCount: starCount,
      hintRaHours: hintRaHours,
      hintDecDegrees: hintDecDegrees,
    ),
    isCurrent: isCurrent,
    logPrefix: 'Background ',
  );

  /// Solve a saved frame for the science pipeline, in the background lane of
  /// [solveInBackground]: it waits for other solves instead of being turned
  /// away, does not show as the operator's solve and leaves the frame record
  /// to the science pipeline. It asks the host to solve without checking for
  /// a solver first and keeps the caller's search radius. Null only when this
  /// service was retired before the solve could start.
  ///
  /// One frame is solved once: a background solve of the same frame waiting
  /// or running at the same time answers both, and the caller with a
  /// position hint lends it to one without, if the solve has not started.
  Future<PlateSolveResult?> solveForScience({
    required String imagePath,
    double? hintRaHours,
    double? hintDecDegrees,
    double? searchRadiusDegrees,
  }) => _solveInLane(
    _LaneSolve(
      imagePath,
      forScience: true,
      hintRaHours: hintRaHours,
      hintDecDegrees: hintDecDegrees,
      searchRadiusDegrees: searchRadiusDegrees,
    ),
    isCurrent: () => true,
  );

  Future<PlateSolveResult?> _solveInLane(
    _LaneSolve request, {
    required bool Function() isCurrent,
    String? logPrefix,
  }) async {
    final frame = request.imagePath;
    final finished = request.frameKey == null
        ? null
        : _finishedByFrame[request.frameKey!];
    if (finished != null) {
      final result = await finished.result;
      if (result != null) return result;
      if (!_hasAuthority || !isCurrent()) return null;
    }
    final other = _laneByFrame[frame];
    // Two background solves of one path are two frames, unless both name the
    // same frame: a looping capture writes each frame to the same file.
    if (other != null &&
        (other.forScience || request.forScience || other.sameFrame(request))) {
      other.lendHint(request);
      if (!request.forScience && other.forScience) {
        await ensureSolverAvailable();
      }
      try {
        final result = await other.result;
        if (result != null) {
          if (_hasAuthority && logPrefix != null && other.forScience) {
            _logSolveResult(result, prefix: logPrefix);
          }
          return result;
        }
      } on PlateSolveSkipped {
        // A science solve is never skipped: it solves the frame itself.
        if (!request.forScience) rethrow;
      }
      if (!_hasAuthority || !isCurrent()) return null;
    }
    _laneByFrame[frame] = request;
    request.result = _runInLane(request, isCurrent: isCurrent);
    final key = request.frameKey;
    if (key != null) {
      _finishedByFrame.remove(key);
      _finishedByFrame[key] = request;
      while (_finishedByFrame.length > _rememberedFrameOutcomes) {
        _finishedByFrame.remove(_finishedByFrame.keys.first);
      }
    }
    try {
      final result = await request.result;
      if (result != null && _hasAuthority && logPrefix != null) {
        _logSolveResult(
          result,
          prefix: logPrefix,
          quiet: !result.success && _gate.failedInARow > kFailuresBeforeBackoff,
        );
      }
      return result;
    } finally {
      if (identical(_laneByFrame[frame], request)) _laneByFrame.remove(frame);
    }
  }

  Future<PlateSolveResult?> _runInLane(
    _LaneSolve request, {
    required bool Function() isCurrent,
  }) async {
    while (_solveInFlight || _backgroundFinished != null) {
      await (_solveInFlight ? _solveFinished : _backgroundFinished)?.future;
      if (!_hasAuthority || !isCurrent()) return null;
    }
    if (!_hasAuthority || !isCurrent()) return null;
    if (!request.forScience) {
      final decision = _gate.decide(
        request.starCount,
        onTransition: _logGateTransition,
      );
      switch (decision) {
        case SolveTheFrame():
          break;
        case TooFewStarsToSolve(:final starCount):
          throw PlateSolveSkipped(
            'Not solved: this frame shows $starCount '
            '${starCount == 1 ? 'star' : 'stars'}, and a solve needs at least '
            '$kMinStarsToSolve.',
          );
        case BackingOff(:final failedInARow, :final framesUntilNextTry):
          throw PlateSolveSkipped(
            'Not solved: the last $failedInARow frames did not solve, so only '
            'some frames are tried. The next try is in $framesUntilNextTry '
            '${framesUntilNextTry == 1 ? 'frame' : 'frames'}.',
          );
      }
    }
    final run = () async {
      if (!request.forScience) await ensureSolverAvailable();
      request.started = true;
      return _solveWithFallbackInternal(
        imagePath: request.imagePath,
        hintRaHours: request.hintRaHours,
        hintDecDegrees: request.hintDecDegrees,
        searchRadiusDegrees: request.searchRadiusDegrees,
        radiusFromSettings: !request.forScience,
        checkSolverFirst: false,
      );
    }();
    final finished = _backgroundFinished = Completer<void>();
    try {
      final result = await run;
      if (!request.forScience && _hasAuthority) {
        _lastGateFailure = result.error;
        _gate.record(result.success, onTransition: _logGateTransition);
      }
      return result;
    } finally {
      if (identical(_backgroundFinished, finished)) _backgroundFinished = null;
      finished.complete();
    }
  }

  /// The reason the last frame the gate let through failed, for the line that
  /// says solves are backing off.
  String? _lastGateFailure;

  void _logGateTransition(UnattendedSolveTransition transition) {
    final logging = _io.logger();
    switch (transition) {
      case UnattendedSolveTransition.tooFewStarsBegan:
        logging.warning(
          'Background plate solves paused: frames show fewer than '
          '$kMinStarsToSolve stars, too few to solve. Solving resumes on the '
          'first frame that shows enough.',
          source: 'PlateSolveService',
        );
      case UnattendedSolveTransition.tooFewStarsEnded:
        logging.info(
          'Background plate solves resumed: the frame shows enough stars.',
          source: 'PlateSolveService',
        );
      case UnattendedSolveTransition.backoffBegan:
        logging.warning(
          'Background plate solves failed on $kFailuresBeforeBackoff frames in '
          'a row (${_lastGateFailure ?? 'no solution'}). Only some frames are '
          'tried, up to one in ${kMaxFramesBetweenTries + 1}, until one solves.',
          source: 'PlateSolveService',
        );
      case UnattendedSolveTransition.backoffEnded:
        logging.info(
          'Background plate solves succeeded again; every frame is solved.',
          source: 'PlateSolveService',
        );
    }
  }

  /// Solve `imagePath` honoring the user's `PlateSolverChoice`.
  ///
  /// - `astap` runs ASTAP only. Failure surfaces verbatim.
  /// - `astrometry` runs astrometry.net only.
  /// - `auto` tries ASTAP first; on failure (and only if astrometry.net is
  ///   reachable) retries with astrometry.net so a missing/broken ASTAP
  ///   doesn't end the session.
  ///
  /// Throws `SolverNotAvailableError` when no solver matches the choice.
  /// Callers (centering dialog, framing wizard, polar alignment) catch
  /// this to render the "Set up plate solver" banner instead of treating
  /// it as a generic solver failure.
  Future<PlateSolveResult> solveWithFallback({
    required String imagePath,
    double? hintRaHours,
    double? hintDecDegrees,
    double? searchRadiusDegrees,
    int? timeoutSeconds,
  }) {
    return _runExclusiveSolve(
      imagePath,
      () => _solveWithFallbackInternal(
        imagePath: imagePath,
        hintRaHours: hintRaHours,
        hintDecDegrees: hintDecDegrees,
        searchRadiusDegrees: searchRadiusDegrees,
        timeoutSeconds: timeoutSeconds,
      ),
    );
  }

  Future<PlateSolveResult> _solveWithFallbackInternal({
    required String imagePath,
    double? hintRaHours,
    double? hintDecDegrees,
    double? searchRadiusDegrees,
    int? timeoutSeconds,
    bool radiusFromSettings = true,
    bool checkSolverFirst = true,
  }) async {
    if (checkSolverFirst) await ensureSolverAvailable();

    // Fall back to the user-configured defaults (Settings → Plate Solving →
    // Solve parameters) when the caller doesn't pin an explicit value, so the
    // desktop solve path honors the same knobs as the headless handlers.
    final appSettings = _io.appSettings();
    final effectiveTimeout =
        timeoutSeconds ?? appSettings?.plateSolveTimeout ?? 60;
    final effectiveRadius = radiusFromSettings
        ? searchRadiusDegrees ?? appSettings?.plateSolveSearchRadius
        : searchRadiusDegrees;

    // One backend solve, against the host's persisted solver choice: the
    // native host runs Auto's ASTAP -> astrometry.net ladder itself.
    return _runSolve(
      imagePath,
      PlateSolverConfig(
        timeoutSeconds: effectiveTimeout,
        searchRadius: effectiveRadius,
        hintRa: hintRaHours,
        hintDec: hintDecDegrees,
      ),
    );
  }
}

/// One solve in the background lane: the frame, its position hint until the
/// solve starts, and its outcome.
class _LaneSolve {
  _LaneSolve(
    this.imagePath, {
    required this.forScience,
    this.frame,
    this.starCount,
    this.hintRaHours,
    this.hintDecDegrees,
    this.searchRadiusDegrees,
  });

  final String imagePath;

  /// Which frame at [imagePath] this is (its capture time); null when the
  /// caller cannot say.
  final Object? frame;

  /// Stars counted in the frame; null when they were not counted.
  final int? starCount;

  (String, Object)? get frameKey {
    final f = frame;
    return f == null ? null : (imagePath, f);
  }

  bool sameFrame(_LaneSolve other) =>
      frame != null && other.frame != null && frame == other.frame;

  /// A science solve keeps its own search radius and does not check for a
  /// solver first.
  final bool forScience;
  double? hintRaHours;
  double? hintDecDegrees;
  double? searchRadiusDegrees;

  /// Set once the hint has been read for the solve.
  bool started = false;
  late final Future<PlateSolveResult?> result;

  bool get _hinted => hintRaHours != null && hintDecDegrees != null;

  /// Takes [other]'s position hint when this solve has none and has not
  /// started.
  void lendHint(_LaneSolve other) {
    if (started || _hinted || !other._hinted) return;
    hintRaHours = other.hintRaHours;
    hintDecDegrees = other.hintDecDegrees;
    searchRadiusDegrees = other.searchRadiusDegrees;
  }
}

/// Whether two results describe the same solve outcome.
///
/// `PlateSolveResult ==` compares its SIP coefficient lists by identity, so a
/// result that crossed the wire never equals the original; this compares
/// their wire forms, in which an unmeasured value is null on both sides.
bool samePlateSolveOutcome(PlateSolveResult a, PlateSolveResult b) =>
    jsonEncode(plateSolveResultToJson(a)) ==
    jsonEncode(plateSolveResultToJson(b));

class PlateSolveState {
  final bool isSolving;
  final PlateSolveResult? lastResult;
  final String? currentImage;

  const PlateSolveState({
    this.isSolving = false,
    this.lastResult,
    this.currentImage,
  });

  PlateSolveState copyWith({
    bool? isSolving,
    PlateSolveResult? lastResult,
    String? currentImage,
  }) {
    return PlateSolveState(
      isSolving: isSolving ?? this.isSolving,
      lastResult: lastResult ?? this.lastResult,
      currentImage: currentImage ?? this.currentImage,
    );
  }
}
