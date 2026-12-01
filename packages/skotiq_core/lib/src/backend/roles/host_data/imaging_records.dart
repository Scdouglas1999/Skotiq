import '../../../models/imaging/session_status.dart';
import '../../../database/daos/images_dao.dart'
    show ProducingNodeThumbnail, StoredWcsDistortion;
import '../../../database/rows/frame_row.dart';
import '../../../database/database.dart' show DbCapturedImage, ImagingSession;

/// The imaging sessions and captured-image rows in the imaging host's
/// database: read, and written as frames arrive. The host's own bookkeeping
/// over them is [ImagingBookkeeping], which only the host's records offer.
abstract interface class ImagingRecords {
  Future<List<ImagingSession>> getAllSessions();

  Future<ImagingSession?> getSessionById(int id);

  Future<List<ImagingSession>> getSessionsForTarget(int targetId);

  /// Returns the new session's id.
  Future<int> startSession({
    String? name,
    int? profileId,
    int? targetId,
    int? sequenceId,
  });

  Future<void> endSession(
    int id, {
    SessionStatus status = SessionStatus.completed,
  });

  /// Closes an abandoned session, dating its end to its last captured frame.
  Future<void> abortSession(int id);

  Future<void> updateSessionStats(
    int id, {
    int? totalExposures,
    int? successfulExposures,
    int? failedExposures,
    double? totalIntegrationSecs,
    double? avgHfr,
    double? avgGuidingRms,
    int? autofocusCount,
  });

  Future<void> updateSessionNotes(int id, String notes);

  Future<DbCapturedImage?> getImageById(int id);

  Future<List<DbCapturedImage>> getImagesForSession(int sessionId);

  Future<List<DbCapturedImage>> getImagesForTarget(int targetId);

  /// The newest [limit] frames of a session, newest first.
  Future<List<DbCapturedImage>> getRecentImagesForSession(
    int sessionId, {
    int limit = 5,
    DateTime? atOrBefore,
  });

  Stream<List<DbCapturedImage>> watchImagesForSession(int sessionId);

  /// Records [row]; returns the new row's id.
  Future<int> createImage(FrameRow row);

  Future<void> updateImageFilePath(int id, String filePath);

  Future<void> rejectImage(int id, String reason);

  Future<void> acceptImage(int id);

  Future<void> updatePlateSolveResult(
    int id, {
    required double solvedRa,
    required double solvedDec,
    required double solvedRotation,
    required double solvedPixelScale,
    double? solvedCd1_1,
    double? solvedCd1_2,
    double? solvedCd2_1,
    double? solvedCd2_2,
    String? solvedSip,
  });

  /// The stored CD matrix and SIP JSON of a solved frame. Null when the row
  /// is absent or the store is a linked host's, which does not serve them.
  Future<StoredWcsDistortion?> getStoredWcsDistortion(int id);

  Future<void> stampProducingNode({
    required int imageId,
    String? producingNodeId,
    String? producingRunId,
    String? runtimeGrade,
    double? eccentricity,
    double? fwhm,
  });

  Future<List<ProducingNodeThumbnail>> getImagesByProducingNode({
    required String producingNodeId,
    String? producingRunId,
    int limit = 100,
  });

  Stream<List<ProducingNodeThumbnail>> watchImagesByProducingNode({
    required String producingNodeId,
    String? producingRunId,
    int limit = 100,
  });

  Future<int> countImagesByProducingNode({
    required String producingNodeId,
    String? producingRunId,
  });
}

/// The imaging host's own bookkeeping over its sessions and frames. Offered
/// by the host's [ImagingRecords] only: a linked client's host does this
/// itself, against its own rows.
abstract interface class ImagingBookkeeping {
  /// Closes every session left `active` with nothing driving it and returns
  /// the ids closed.
  Future<List<int>> closeOrphanedSessions({required String cause});

  /// Re-opens an interrupted session so a recovery resumes it.
  Future<void> reopenSession(int id);

  /// Records the equipment this session runs with, so a continued session can
  /// re-apply it.
  Future<void> updateEquipmentSnapshot(int id, String snapshotJson);

  /// Starts writing the thumbnail of a frame this process just stored.
  void scheduleThumbnail({required int imageId, required String fitsPath});

  /// Publishes a solved frame once Science has graded it, so the sky atlas
  /// and transient scan take it. It runs in the
  /// background and never delays the next exposure.
  void notifyGradedFrame(int id);
}
