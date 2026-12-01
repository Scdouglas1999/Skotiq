import '../backend/frame_review.dart';
import 'host_role.dart';

/// The Image Grader's review: the native sequencer's in this process, the
/// linked host's on a client.
final frameReviewProvider = hostRoleProvider<FrameReview>(
  here: (ref) => const NativeFrameReview(),
  linked: (ref, host) => host.science,
  name: 'frameReviewProvider',
);
