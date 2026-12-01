import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';

/// How many decoded sub thumbnails stay resident.
///
/// Sized well past a full viewport of the 200px grid so ordinary scrolling
/// never evicts, and small enough that a 500-sub night cannot pin the whole
/// set: at a typical ~40 KB JPEG that is roughly 5 MB.
const int _subThumbnailCacheCapacity = 128;

/// Decoded thumbnail bytes for one sub, memoized across cell recycling.
///
/// `GridView.builder` disposes a cell the moment it leaves the viewport, so
/// fetching in the tile's own `initState` re-issued a decode (FFI backend) or a
/// full HTTP GET (paired tablet) every time the operator scrolled back. Keyed
/// on the image id and retained through [_subThumbnailRetentionProvider], which
/// bounds how many stay in memory.
final subThumbnailProvider =
    FutureProvider.autoDispose.family<Uint8List, int>((ref, imageId) {
  ref.watch(_subThumbnailRetentionProvider).retain(imageId, ref.keepAlive());
  return ref.watch(imagingBackendProvider).getImageThumbnail(imageId);
});

final _subThumbnailRetentionProvider = Provider<_ThumbnailRetention>((ref) {
  final retention = _ThumbnailRetention(_subThumbnailCacheCapacity);
  ref.onDispose(retention.clear);
  return retention;
});

/// Holds the keep-alive links for the most recently requested thumbnails and
/// closes the oldest once [capacity] is exceeded, letting Riverpod dispose that
/// entry and free its bytes.
class _ThumbnailRetention {
  _ThumbnailRetention(this.capacity);

  final int capacity;
  final Map<int, KeepAliveLink> _links = <int, KeepAliveLink>{};

  void retain(int imageId, KeepAliveLink link) {
    _links.remove(imageId)?.close();
    _links[imageId] = link;
    while (_links.length > capacity) {
      _links.remove(_links.keys.first)?.close();
    }
  }

  void clear() {
    for (final link in _links.values) {
      link.close();
    }
    _links.clear();
  }
}
