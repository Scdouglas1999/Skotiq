part of '../network_backend.dart';

/// A linked client's flat run. The imaging host exposes; this process only
/// submits the draft, cancels, and reads status and one preview.
class HostFlatWizard extends _HostDomain {
  HostFlatWizard(super.link);
  Future<Map<String, dynamic>> startFlatWizardRun(Map<String, dynamic> draft) =>
      _post(FlatWizardApi.run, body: draft);

  Future<Map<String, dynamic>> cancelFlatWizardRun() =>
      _post(FlatWizardApi.cancelRun);

  Future<Map<String, dynamic>> getFlatWizardState() =>
      _get(FlatWizardApi.runState);

  Future<CapturedImageResult> getFlatWizardPreview(String key) async {
    final downloaded = await _downloadBytesWithHeaders(
      FlatWizardApi.preview,
      query: {'key': key},
    );
    final meta = _headerValue(downloaded.headers, 'x-image-meta');
    if (meta == null || meta.isEmpty) {
      throw StateError('Flat preview metadata is missing');
    }
    return decodeRemoteJpegWire(
      jpegBytes: downloaded.bytes,
      metaHeaderBase64: meta,
    );
  }
}
