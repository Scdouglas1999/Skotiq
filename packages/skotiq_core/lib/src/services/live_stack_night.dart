import 'package:skotiq_astro/skotiq_astro.dart'
    show AstronomyCalculations, observingNightWindow;

import '../database/daos/images_dao.dart';
import '../database/daos/sessions_dao.dart';
import '../database/daos/targets_dao.dart';
import '../database/database.dart' show DbCapturedImage;
import '../database/rows/frame_type_record.dart';

/// The field and binning of a stack armed during a run. A known target and
/// profile can bring in an earlier run from the same observing night.
class LiveStackNight {
  LiveStackNight(this.sessionId, DateTime now, {double? longitude})
    : window = _windowAt(now, longitude);

  final int sessionId;
  final ({DateTime start, DateTime end}) window;
  final _seen = <String>{};
  int? _targetId;
  bool _fieldKnown = false;
  String? _unresolvedName;
  Set<String> _targetSteps = const {};
  ({int x, int y})? _binning;

  static ({DateTime start, DateTime end}) _windowAt(
    DateTime now,
    double? longitude,
  ) {
    if (longitude == null) return observingNightWindow(now);
    final night = AstronomyCalculations.nightDateOf(
      now,
      longitudeDeg: longitude,
    );
    return (
      start: AstronomyCalculations.nightStartOf(night, longitudeDeg: longitude),
      end: AstronomyCalculations.nightStartOf(
        night.addDays(1),
        longitudeDeg: longitude,
      ),
    );
  }

  Future<List<DbCapturedImage>> earlierFrames({
    required ImagesDao images,
    required SessionsDao sessions,
    required TargetsDao targets,
    required String? targetName,
    required int? catalogTargetId,
    required Set<String> targetSteps,
  }) async {
    _targetSteps = targetSteps;
    _targetId =
        catalogTargetId ??
        (targetName == null
            ? null
            : (await targets.getTargetByName(targetName))?.id);
    if (_targetId == null) _unresolvedName = targetName;
    final session = await sessions.getSessionById(sessionId);
    final rows = await images.getImagesCapturedBetween(
      window.start,
      window.end,
    );
    final kept = rows.where((r) => r.isAcceptedLight && r.filePath.isNotEmpty);
    final inSession = kept.where((r) => r.sessionId == sessionId);
    // The run can be between steps. Its latest saved field is a reference
    // when there is no current target; with no frame yet, the first live
    // light will establish the field and binning.
    if (targetName == null && _targetId == null && inSession.isNotEmpty) {
      _targetId = inSession.last.targetId;
    }
    _fieldKnown =
        _targetId != null || targetName != null || inSession.isNotEmpty;
    final sessionIds = {sessionId};
    final profile = session?.profileId;
    if (_targetId != null && profile != null) {
      final earlierRuns = kept.map((r) => r.sessionId).whereType<int>().toSet()
        ..remove(sessionId);
      for (final id in earlierRuns) {
        if ((await sessions.getSessionById(id))?.profileId == profile) {
          sessionIds.add(id);
        }
      }
    }
    final field = kept
        .where((r) => sessionIds.contains(r.sessionId) && _sameField(r))
        .toList();
    if (field.isNotEmpty) _binning = (x: field.last.binX, y: field.last.binY);
    return field;
  }

  bool _sameField(DbCapturedImage row) {
    if (_unresolvedName != null) {
      // An ad-hoc target whose catalog binding failed can still be identified
      // by its own producing steps within this run. Two null IDs prove nothing.
      return row.sessionId == sessionId &&
          _targetSteps.contains(row.producingNodeId);
    }
    return !_fieldKnown || row.targetId == _targetId;
  }

  Future<bool> takeIncoming(DbCapturedImage row, TargetsDao targets) async {
    if (row.sessionId != sessionId) return false;
    final name = _unresolvedName;
    if (name != null &&
        row.targetId != null &&
        (await targets.getTargetById(
              row.targetId!,
            ))?.name.trim().toLowerCase() ==
            name.trim().toLowerCase()) {
      _targetId = row.targetId;
      _unresolvedName = null;
    }
    return take(row);
  }

  bool take(DbCapturedImage row) {
    final bin = (x: row.binX, y: row.binY);
    if (!_sameField(row) ||
        !row.isAcceptedLight ||
        row.capturedAt.isBefore(window.start) ||
        !row.capturedAt.isBefore(window.end) ||
        row.filePath.isEmpty ||
        (_binning != null && _binning != bin)) {
      return false;
    }
    _fieldKnown = true;
    _targetId = row.targetId;
    _binning ??= bin;
    return _seen.add(row.filePath);
  }
}
