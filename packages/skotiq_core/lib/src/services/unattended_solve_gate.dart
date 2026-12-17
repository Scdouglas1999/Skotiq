/// Which frames the app solves on its own, unasked: the background solve of
/// the frame on screen and its annotation.
///
/// A frame with fewer stars than a solve can match is not handed to the
/// solver, and after several failed frames in a row only every few frames is
/// tried until one solves. A failed blind solve holds the one solver process
/// for up to its whole timeout, so solving every frame of a field that does
/// not solve delays the solves a run waits for.
library;

import 'dart:math' as math;

/// Fewest stars a plate solve can match. A solver matches quads of stars, so
/// a frame needs four at least; ASTAP gave up on every frame of the field test
/// that showed 0 to 3 ("Only 1 stars found").
const int kMinStarsToSolve = 4;

/// Failed frames in a row before solves back off.
const int kFailuresBeforeBackoff = 3;

/// Most frames skipped between two tries while backing off.
const int kMaxFramesBetweenTries = 8;

/// What the gate says about one frame.
sealed class UnattendedSolveDecision {
  const UnattendedSolveDecision();
}

/// Solve the frame.
final class SolveTheFrame extends UnattendedSolveDecision {
  const SolveTheFrame();
}

/// The frame shows [starCount] stars, fewer than [kMinStarsToSolve].
final class TooFewStarsToSolve extends UnattendedSolveDecision {
  const TooFewStarsToSolve(this.starCount);
  final int starCount;
}

/// Recent frames did not solve; the next try is [framesUntilNextTry] frames
/// from this one.
final class BackingOff extends UnattendedSolveDecision {
  const BackingOff({
    required this.failedInARow,
    required this.framesUntilNextTry,
  });
  final int failedInARow;
  final int framesUntilNextTry;
}

/// A change worth one log line: the gate began or stopped skipping frames.
enum UnattendedSolveTransition {
  /// Frames began showing too few stars to solve.
  tooFewStarsBegan,

  /// A frame shows enough stars again.
  tooFewStarsEnded,

  /// Frames failed [kFailuresBeforeBackoff] times in a row; only some are
  /// tried from now on.
  backoffBegan,

  /// A frame solved after solves had backed off.
  backoffEnded,
}

/// The state behind [UnattendedSolveDecision]s, one per solve service.
class UnattendedSolveGate {
  int _failedInARow = 0;
  int _framesUntilNextTry = 0;
  bool _tooFewStars = false;

  /// Failed frames in a row, counting only frames the solver ran on.
  int get failedInARow => _failedInARow;

  bool get isBackingOff => _failedInARow >= kFailuresBeforeBackoff;

  /// Decide about the next frame; [starCount] is null when the frame's stars
  /// were not counted. Calls [onTransition] when this frame starts or ends a
  /// stretch of skipped frames.
  UnattendedSolveDecision decide(
    int? starCount, {
    void Function(UnattendedSolveTransition transition)? onTransition,
  }) {
    if (starCount != null && starCount < kMinStarsToSolve) {
      if (!_tooFewStars) {
        _tooFewStars = true;
        onTransition?.call(UnattendedSolveTransition.tooFewStarsBegan);
      }
      return TooFewStarsToSolve(starCount);
    }
    if (_tooFewStars && starCount != null) {
      _tooFewStars = false;
      onTransition?.call(UnattendedSolveTransition.tooFewStarsEnded);
    }
    if (!isBackingOff) return const SolveTheFrame();
    if (_framesUntilNextTry > 0) {
      final decision = BackingOff(
        failedInARow: _failedInARow,
        framesUntilNextTry: _framesUntilNextTry,
      );
      _framesUntilNextTry--;
      return decision;
    }
    return const SolveTheFrame();
  }

  /// Record how a frame the gate let through came out.
  void record(
    bool solved, {
    void Function(UnattendedSolveTransition transition)? onTransition,
  }) {
    if (solved) {
      final wasBackingOff = isBackingOff;
      _failedInARow = 0;
      _framesUntilNextTry = 0;
      if (wasBackingOff) {
        onTransition?.call(UnattendedSolveTransition.backoffEnded);
      }
      return;
    }
    _failedInARow++;
    if (_failedInARow == kFailuresBeforeBackoff) {
      onTransition?.call(UnattendedSolveTransition.backoffBegan);
    }
    if (isBackingOff) {
      // 1, 2, 4, then every kMaxFramesBetweenTries frames.
      final doublings = math.min(_failedInARow - kFailuresBeforeBackoff, 3);
      _framesUntilNextTry = math.min(1 << doublings, kMaxFramesBetweenTries);
    }
  }
}
