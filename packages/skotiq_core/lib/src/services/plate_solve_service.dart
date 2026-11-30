// ignore_for_file: unused_local_variable

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../backend/skotiq_backend.dart';
import '../errors/error_text.dart';
import '../models/imaging/plate_solve_wire.dart';
import '../models/plate_solver.dart' as ps_model;
import '../providers/async_scope.dart';
import '../providers/settings_provider.dart';
import '../providers/logging_service_provider.dart';
import '../utils/async_scope.dart';

final _kEmptyCoeffs = Float64List(0);

/// Thrown by `PlateSolveService.solveWithFallback()` when no plate solver
/// is reachable on disk. The settings UI catches this to render the
/// `PlateSolverRequiredBanner` rather than treating it as a generic error.
class SolverNotAvailableError implements Exception {
  final String message;
  const SolverNotAvailableError(this.message);

  @override
  String toString() => 'SolverNotAvailableError: $message';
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

class PlateSolveService {
  final Ref _ref;
  final Future<void> Function(String imagePath, PlateSolveResult result)?
  _keepWithFrameRecord;
  final AsyncScope<SkotiqBackend> _host;
  final StateController<PlateSolveState> _stateController;
  bool _solveInFlight = false;
  Completer<void>? _solveFinished;

  /// The background solve running now, if any (see [solveInBackground]).
  Future<PlateSolveResult>? _backgroundSolve;

  /// The newest background-lane solve of each frame, waiting or running.
  final Map<String, _LaneSolve> _laneByFrame = {};

  /// [keepWithFrame] writes a successful solve to the record of the frame it
  /// solved; the provider passes the frame-record writer.
  PlateSolveService(
    this._ref, {
    Future<void> Function(String imagePath, PlateSolveResult result)?
    keepWithFrame,
  }) : _keepWithFrameRecord = keepWithFrame,
       _host = _ref.providerBackendScope(),
       _stateController = _ref.read(plateSolveStateProvider.notifier);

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
    while (_backgroundSolve != null) {
      try {
        await _backgroundSolve;
      } catch (_) {
        // Its outcome is its own caller's to report.
      }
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
      _ref.read(plateSolveStateProvider.notifier).state = _ref
          .read(plateSolveStateProvider)
          .copyWith(isSolving: true, currentImage: imagePath);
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
          final state = _ref.read(plateSolveStateProvider);
          if (state.isSolving) {
            _ref.read(plateSolveStateProvider.notifier).state = state.copyWith(
              isSolving: false,
            );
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
      _ref
          .read(loggingServiceProvider)
          .warning(
            'Could not keep the solve of $imagePath with its frame record: $e',
            source: 'PlateSolveService',
          );
    }
  }

  void retire() {
    _solveInFlight = false;
    _stateController.state = const PlateSolveState();
  }

  Future<PlateSolveResult> _runSolve(
    String imagePath,
    PlateSolverConfig config,
  ) async {
    try {
      // Use backend's plateSolve - works for both local (FFI) and remote (Network)
      return await _host.value.plateSolve(
        imagePath: imagePath,
        // PlateSolverConfig is app-canonical HOURS; the native bridge and
        // sequencer DeviceOps contract take solver hints in DEGREES.
        ra: config.hintRa == null ? null : config.hintRa! * 15.0,
        dec: config.hintDec,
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
    final state = _ref.read(plateSolveStateProvider);
    // A linked client can already hold this outcome from the host's broadcast
    // of the same solve; keeping that object stops identity-keyed listeners
    // from recording one solve twice.
    final previous = state.lastResult;
    final kept = previous != null && samePlateSolveOutcome(previous, result)
        ? previous
        : result;
    _ref.read(plateSolveStateProvider.notifier).state = state.copyWith(
      isSolving: false,
      lastResult: kept,
    );
    _logSolveResult(result);
  }

  void _logSolveResult(PlateSolveResult result, {String prefix = ''}) {
    final logging = _ref.read(loggingServiceProvider);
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
    final logging = _ref.read(loggingServiceProvider);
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
    final logging = _ref.read(loggingServiceProvider);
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
  /// availability cache so the next `is_plate_solver_available` call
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

  /// Background annotations wait for interactive solves and keep only the
  /// current frame. File paths alone cannot identify an image: live-view FITS
  /// files are reused, so an older result must not be reused by path.
  Future<PlateSolveResult?> solveForAnnotation({
    required String imagePath,
    required bool Function() isCurrent,
    double? hintRaHours,
    double? hintDecDegrees,
  }) async {
    while (_solveInFlight) {
      await _solveFinished!.future;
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
  /// is the same solve (see [solveForScience]).
  ///
  /// Throws [SolverNotAvailableError] when no solver is set up.
  Future<PlateSolveResult?> solveInBackground({
    required String imagePath,
    required bool Function() isCurrent,
    double? hintRaHours,
    double? hintDecDegrees,
  }) => _solveInLane(
    _LaneSolve(
      imagePath,
      forScience: false,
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
    final other = _laneByFrame[frame];
    // Two background solves of one path are two frames: a looping capture
    // writes each frame to the same file.
    if (other != null && (other.forScience || request.forScience)) {
      other.lendHint(request);
      if (!request.forScience && other.forScience) {
        await ensureSolverAvailable();
      }
      final result = await other.result;
      if (result != null) {
        if (_hasAuthority && logPrefix != null && other.forScience) {
          _logSolveResult(result, prefix: logPrefix);
        }
        return result;
      }
      if (!_hasAuthority || !isCurrent()) return null;
    }
    _laneByFrame[frame] = request;
    request.result = _runInLane(request, isCurrent: isCurrent);
    try {
      final result = await request.result;
      if (result != null && _hasAuthority && logPrefix != null) {
        _logSolveResult(result, prefix: logPrefix);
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
    while (_solveInFlight || _backgroundSolve != null) {
      final waitFor = _solveInFlight
          ? _solveFinished?.future
          : _backgroundSolve;
      try {
        await waitFor;
      } catch (_) {
        // Another caller's failure; this solve still runs.
      }
      if (!_hasAuthority || !isCurrent()) return null;
    }
    if (!_hasAuthority || !isCurrent()) return null;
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
    _backgroundSolve = run;
    try {
      return await run;
    } finally {
      if (identical(_backgroundSolve, run)) _backgroundSolve = null;
    }
  }

  /// Solve `imagePath` honouring the user's `PlateSolverChoice`.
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
    // desktop solve path honours the same knobs as the headless handlers.
    final appSettings = _ref.read(appSettingsProvider).valueOrNull;
    final effectiveTimeout =
        timeoutSeconds ?? appSettings?.plateSolveTimeout ?? 60;
    final effectiveRadius = radiusFromSettings
        ? searchRadiusDegrees ?? appSettings?.plateSolveSearchRadius
        : searchRadiusDegrees;
    final forceBlind = appSettings?.blindSolve ?? false;
    final effectiveHintRa = forceBlind ? null : hintRaHours;
    final effectiveHintDec = forceBlind ? null : hintDecDegrees;

    // One backend solve, against the host's persisted solver choice: the
    // native host runs Auto's ASTAP -> astrometry.net ladder itself.
    return _runSolve(
      imagePath,
      PlateSolverConfig(
        timeoutSeconds: effectiveTimeout,
        searchRadius: effectiveRadius,
        hintRa: effectiveHintRa,
        hintDec: effectiveHintDec,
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
    this.hintRaHours,
    this.hintDecDegrees,
    this.searchRadiusDegrees,
  });

  final String imagePath;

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

final plateSolveStateProvider = StateProvider<PlateSolveState>((ref) {
  return const PlateSolveState();
});
