import 'dart:io';

import 'package:skotiq_core/backend.dart';

import '../../../services/file_download_service.dart';
import '../../../services/path_picker_port.dart';

/// Download the full-resolution image [imageId] from the connected imaging
/// host to a temp file (streamed + resumable via
/// [ImagingBackend.downloadImage]) and then hand it to the user:
///
///   * Desktop (Linux/macOS/Windows): a native "Save as…" picker; the temp
///     file is moved to the chosen location.
///   * Mobile (Android/iOS): the system share sheet (`share_plus`) so the
///     operator can drop it into Photos, Files, Drive, etc.
///
/// This works over a remote pairing (the host streams the bytes) AND for a
/// local host (the client backend copies its own file). Progress is reported
/// through [onProgress] in `[0, 1]`.
Future<FileDownloadOutcome> downloadImageToDevice({
  required ImagingBackend backend,
  required int imageId,
  required String fileName,
  void Function(double progress)? onProgress,
  // Test seams — default to the real platform behaviour.
  PathPicker pathPicker = const PlatformPathPicker(),
  MobileFileShare? mobileShare,
  Future<Directory> Function()? temporaryDirectory,
}) async {
  if (imageId <= 0) {
    return const FileDownloadOutcome.failed('Image id is not valid.');
  }
  final safeName = fileName.trim().isEmpty ? 'capture-$imageId.fits' : fileName;
  return downloadFileToDevice(
    fileName: safeName,
    tempKey: '$imageId',
    fetch: (localPath, progress) => downloadImageBytesTo(
      backend: backend,
      imageId: imageId,
      localPath: localPath,
      onProgress: progress,
    ),
    onProgress: onProgress,
    pathPicker: pathPicker,
    mobileShare: mobileShare,
    temporaryDirectory: temporaryDirectory,
  );
}

/// Thin indirection over [ImagingBackend.downloadImage] so the destination
/// logic above is unit-testable against a fake backend without a real socket.
Future<void> downloadImageBytesTo({
  required ImagingBackend backend,
  required int imageId,
  required String localPath,
  void Function(double)? onProgress,
}) {
  return backend.downloadImage(imageId, localPath, onProgress: onProgress);
}
