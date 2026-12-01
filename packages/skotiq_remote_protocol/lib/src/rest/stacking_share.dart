/// Bodies of the Stack & Share routes (`StackingApi.shareSelection`,
/// `StackingApi.shareRun`): a linked client asks the imaging host to stack one
/// of its sessions. The host reads request bodies with its own request
/// validation; clients encode them here and decode the answers with the
/// `fromJson` readers. Host file paths never cross: the selection is counts,
/// and a finished run is the id of the host's saved result.
library;

import '../wire/json_fields.dart';

/// `POST /api/stacking/share/selection` and `POST /api/stacking/share`: the
/// host session to stack and the run's settings ([config] is the core
/// `StackAndShareConfig` in its wire form).
class StackAndShareSessionRequest {
  const StackAndShareSessionRequest({
    required this.sessionId,
    required this.config,
  });

  final int sessionId;
  final Map<String, Object?> config;

  Map<String, Object?> toJson() => {'sessionId': sessionId, 'config': config};
}

/// What a Stack & Share run of a session would stack: the answer of
/// `POST /api/stacking/share/selection`, and what the launcher shows before
/// the operator starts the run.
class StackSelectionCounts {
  const StackSelectionCounts({
    required this.targetName,
    required this.perFilterCounts,
    required this.totalIntegrationSecs,
    required this.selectedCount,
    required this.excludedCount,
  });

  final String? targetName;

  /// Selected frames per filter.
  final Map<String, int> perFilterCounts;

  /// Exposure time of the selected frames, in seconds.
  final double totalIntegrationSecs;
  final int selectedCount;

  /// Frames the quality and acceptance gates left out.
  final int excludedCount;

  Map<String, Object?> toJson() => {
    'targetName': targetName,
    'perFilterCounts': perFilterCounts,
    'totalIntegrationSecs': totalIntegrationSecs,
    'selectedCount': selectedCount,
    'excludedCount': excludedCount,
  };

  factory StackSelectionCounts.fromJson(Map<String, dynamic> json) {
    const row = 'stack selection';
    final rawCounts = json['perFilterCounts'];
    if (rawCounts is! Map) {
      throw const FormatException('$row.perFilterCounts must be an object');
    }
    final counts = Map<String, dynamic>.from(rawCounts);
    return StackSelectionCounts(
      targetName: optionalString(json, 'targetName', row),
      perFilterCounts: {
        for (final filter in counts.keys)
          filter: requiredInt(counts, filter, '$row.perFilterCounts', min: 0),
      },
      totalIntegrationSecs: requiredDouble(
        json,
        'totalIntegrationSecs',
        row,
        min: 0,
      ),
      selectedCount: requiredInt(json, 'selectedCount', row, min: 1),
      excludedCount: requiredInt(json, 'excludedCount', row, min: 0),
    );
  }
}

/// The result of a finished `stacking.stack-and-share` job: the id of the
/// stacked result the host saved, read through `StackingApi.savedResult`.
class StackAndShareRunDone {
  const StackAndShareRunDone({required this.resultId});

  final int resultId;

  Map<String, Object?> toJson() => {'resultId': resultId};

  factory StackAndShareRunDone.fromJson(Map<String, dynamic> json) =>
      StackAndShareRunDone(
        resultId: requiredInt(json, 'resultId', 'stack and share run', min: 1),
      );
}
