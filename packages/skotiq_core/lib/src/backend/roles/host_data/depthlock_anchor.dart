import '../../../models/depthlock/depthlock_anchor.dart';

/// Turns a region marked on one of the imaging host's frames into the
/// definition a new DepthLock goal opens on.
///
/// The host anchors it from its own record of the frame: the frame's header
/// solution, else the plate solve it recorded for the frame. A client sends
/// only the frame and the rectangles, so every client anchors the same way.
abstract interface class DepthLockAnchor {
  /// Throws [DepthLockAnchorRefusal] when the frame cannot anchor a goal.
  Future<DepthLockAnchoredGoal> anchor(DepthLockAnchorRequest request);
}
