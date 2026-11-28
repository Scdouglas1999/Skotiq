import 'dart:convert';

import '../database/daos/integrated_masters_dao.dart';
import '../models/imaging/integrated_master.dart';
import '../models/imaging/integration_curve.dart';

/// The master a review of [subIds] shows, or null when they produced none.
///
/// A master is in scope when it folded at least one of the subs (its fold
/// records in `integrated_master_frames`); the newest such master of
/// [library] (newest first) wins, else the in-scope master read directly. A
/// [targetWide] review also takes the newest of [library], since every master
/// of the target is in scope; a session review does not, so another night's
/// stack is never shown as this night's result. A failed scoping query is
/// passed to [onSoftFailure] and falls through to the target rule.
Future<IntegratedMaster?> reviewedMasterOf({
  required IntegratedMastersDao masters,
  required List<IntegratedMaster> library,
  required Iterable<int> subIds,
  required bool targetWide,
  void Function(Object error)? onSoftFailure,
}) async {
  if (subIds.isNotEmpty) {
    try {
      final scoped = await masters.masterIdsForImages(subIds);
      if (scoped.isNotEmpty) {
        final scopedSet = scoped.toSet();
        for (final m in library) {
          if (scopedSet.contains(m.id)) return m;
        }
        // In scope but outside the library (a master row with no target
        // while the review resolved one).
        final direct = await masters.getById(scoped.first);
        if (direct != null) return direct;
      }
    } catch (e) {
      onSoftFailure?.call(e);
    }
  }
  if (targetWide) return library.isNotEmpty ? library.first : null;
  return null;
}

/// A master's marginal-SNR curve and the ordered sub paths it was computed
/// over, from its `improvement_curve_json` column; `(null, [])` when absent.
/// Throws when the JSON does not read.
(IntegrationCurve?, List<String>) decodeImprovementCurve(String? json) {
  if (json == null || json.trim().isEmpty) return (null, const <String>[]);
  final decoded = jsonDecode(json);
  if (decoded is! Map<String, dynamic>) return (null, const <String>[]);
  final rawPopulation = decoded['population'];
  final population = <String>[
    if (rawPopulation is List)
      for (final e in rawPopulation)
        if (e is String) e,
  ];
  return (IntegrationCurve.fromJson(decoded), population);
}
