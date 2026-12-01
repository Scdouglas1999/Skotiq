import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'backend_provider.dart';
import 'imaging_provider.dart';
import '../services/capture_preview_loader.dart';
import '../services/imaging_service.dart' show currentImageProvider;

final capturePreviewPublisherProvider = Provider<CapturePreviewPublisher>((
  ref,
) {
  ref.watch(backendProvider);
  final publisher = CapturePreviewPublisher(
    backend: () => ref.read(backendProvider),
    shown: () => ref.read(currentImageProvider),
    show: (image) => ref.read(currentImageProvider.notifier).state = image,
    showStats: (stats) =>
        ref.read(lastImageStatsProvider.notifier).state = stats,
  );
  ref.onDispose(publisher.cancelPending);
  return publisher;
});
