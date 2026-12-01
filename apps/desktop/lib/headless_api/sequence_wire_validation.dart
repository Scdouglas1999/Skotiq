/// The pre-flight of `POST /api/sequencer/load`, which hands a caller's wire
/// JSON to the native executor without ever building an app [Sequence]: the
/// native wire check (`skotiq_sequencer::wire_check`) owns the rules, and the
/// host answers its findings with the body `SequenceValidationException`
/// gives, so a remote dashboard renders a refused load with the pre-flight
/// panel it already has.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show ApiSequenceWireIssue, NativeBridge, apiSequencerCheckWireJson;

/// The native wire check's findings against a sequence's wire JSON.
final sequenceWireCheckProvider =
    Provider<List<ApiSequenceWireIssue> Function(String json)>(
      (ref) => (json) {
        NativeBridge.requireNative('check a sequence before loading it');
        return apiSequencerCheckWireJson(json: json);
      },
      name: 'sequenceWireCheckProvider',
    );

/// One finding against a wire sequence, in the shape of
/// `SequenceValidationException.toJsonBody`'s `issues` entries.
class SequenceWireIssue {
  final bool isError;
  final String title;
  final String description;
  final String code;
  final String? affectedNodeId;
  final String? resolutionHint;

  SequenceWireIssue.fromNative(ApiSequenceWireIssue issue)
    : isError = issue.isError,
      title = issue.title,
      description = issue.description,
      code = issue.code,
      affectedNodeId = issue.affectedNodeId,
      resolutionHint = issue.resolutionHint;

  Map<String, Object?> toJson() => {
    'severity': isError ? 'error' : 'warning',
    'category': 'targets',
    'title': title,
    'description': description,
    'code': code,
    if (affectedNodeId != null) 'affectedNodeId': affectedNodeId,
    if (resolutionHint != null) 'resolutionHint': resolutionHint,
  };
}

/// The 400 body for a refused sequence, shaped like
/// `SequenceValidationException.toJsonBody()` so both start paths answer
/// alike.
Map<String, Object?> sequenceWireValidationBody(
  List<SequenceWireIssue> issues,
) {
  final errors = issues.where((i) => i.isError).toList(growable: false);
  return {
    'error': 'sequence_validation_failed',
    'code': 'sequence_validation_failed',
    'message':
        'Cannot run sequence: ${errors.length} validation '
        '${errors.length == 1 ? 'error' : 'errors'}: '
        '${errors.map((e) => e.title).join('; ')}',
    'errorCount': errors.length,
    'warningCount': issues.length - errors.length,
    'issues': issues.map((i) => i.toJson()).toList(growable: false),
  };
}
