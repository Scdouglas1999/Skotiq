import '../../../models/depthlock/depthlock_anchor.dart';
import '../../network_backend.dart';
import '../../roles/host_data/depthlock_anchor.dart';

/// Regions anchored by a linked host, over `/api/depthlock/reference/anchor`.
final class RemoteDepthLockAnchor implements DepthLockAnchor {
  RemoteDepthLockAnchor(this._host);

  final NetworkBackend _host;

  @override
  Future<DepthLockAnchoredGoal> anchor(DepthLockAnchorRequest request) =>
      _host.anchorDepthLockRegion(request);
}
