/// Bodies of `POST /api/stacking/frames` (`StackingApi.addFrames`): a linked
/// client hands the imaging host frames already on its disk to add to the
/// running live stack. The host adds them in order as a `stacking.add-frames`
/// job; the client sees the stack grow through the host's runtime channel and
/// fetches the pixels once per new revision, not once per frame.
library;

import '../wire/json_fields.dart';

/// The host paths of the frames to add, oldest first.
class LiveStackFramesRequest {
  const LiveStackFramesRequest({required this.imagePaths});

  final List<String> imagePaths;

  Map<String, Object?> toJson() => {'imagePaths': imagePaths};
}

/// The result of a finished `stacking.add-frames` job.
class LiveStackFramesDone {
  const LiveStackFramesDone({
    required this.framesAdded,
    required this.framesTotal,
  });

  /// Frames that joined the stack; the others were refused, skipped by a
  /// gate, or left when the stack stopped.
  final int framesAdded;
  final int framesTotal;

  Map<String, Object?> toJson() => {
    'framesAdded': framesAdded,
    'framesTotal': framesTotal,
  };

  factory LiveStackFramesDone.fromJson(Map<String, dynamic> json) {
    const row = 'live stack frames';
    return LiveStackFramesDone(
      framesAdded: requiredInt(json, 'framesAdded', row, min: 0),
      framesTotal: requiredInt(json, 'framesTotal', row, min: 0),
    );
  }
}
