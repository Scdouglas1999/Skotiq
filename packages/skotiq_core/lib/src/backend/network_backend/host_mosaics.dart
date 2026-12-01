part of '../network_backend.dart';

/// The durable mosaic projects a linked imaging host keeps
/// (`/api/mosaic/projects`). Bodies are the `MosaicProjectWire` shapes; the
/// host integrates and stitches as jobs.
class HostMosaics extends _HostDomain {
  HostMosaics(super.link);

  /// A whole project's panels integrate in one job, so its wait is longer
  /// than one integration's.
  static const Duration _projectJobTimeout = Duration(hours: 6);

  Future<List<Map<String, dynamic>>> mosaicListProjects() async {
    final response = await _get(MosaicApi.listProjects);
    final projects = response['projects'];
    if (projects is! List) {
      throw const FormatException(
        'GET /api/mosaic/projects response field `projects` must be an array',
      );
    }
    return [
      for (final project in projects) Map<String, dynamic>.from(project as Map),
    ];
  }

  /// The project, its panels and masters; null when the host has no project
  /// [projectId].
  Future<Map<String, dynamic>?> mosaicGetProject(int projectId) async {
    try {
      return await _get(MosaicApi.getProject, path: {'projectId': projectId});
    } on ServerError catch (error) {
      if (error.httpStatus == 404) return null;
      rethrow;
    }
  }

  Future<int> mosaicCreateProject(Map<String, dynamic> design) async {
    final response = await _post(
      MosaicApi.createProject,
      body: {'design': design},
      maxAttempts: 1,
    );
    return requiredInt(
      response,
      'projectId',
      'POST /api/mosaic/projects',
      min: 1,
    );
  }

  Future<Map<String, dynamic>> mosaicCaptureRequest(int projectId) =>
      _get(MosaicApi.captureRequest, path: {'projectId': projectId});

  Future<void> mosaicMarkCapturing(int projectId) async {
    await _post(
      MosaicApi.markCapturing,
      path: {'projectId': projectId},
      body: const {},
    );
  }

  /// Integrate every panel on the host; returns the job's
  /// `{outcomes: [...]}`.
  Future<Map<String, dynamic>> mosaicIntegrate(
    int projectId,
    Map<String, dynamic> settings,
  ) => _runPostSessionJob(
    MosaicApi.integrateProject,
    {'settings': settings},
    path: {'projectId': projectId},
    timeout: _projectJobTimeout,
  );

  Future<void> mosaicStitch(int projectId) async {
    await _runPostSessionJob(
      MosaicApi.stitchProject,
      const {},
      path: {'projectId': projectId},
      timeout: _projectJobTimeout,
    );
  }

  /// The preview PNG of one of the project's masters.
  Future<Uint8List> mosaicMasterPreview(int projectId, int masterId) =>
      _downloadBytes(
        MosaicApi.masterPreview,
        path: {'projectId': projectId, 'masterId': masterId},
      );
}
