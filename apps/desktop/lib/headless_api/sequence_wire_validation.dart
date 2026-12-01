/// The pre-flight of `POST /api/sequencer/load`, which hands a caller's wire
/// JSON to the native executor without ever building an app [Sequence]: the
/// native wire check (`skotiq_sequencer::wire_check`) owns the rules, and the
/// host answers its findings with the body `SequenceValidationException`
/// gives, so a remote dashboard renders a refused load with the pre-flight
/// panel it already has.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/backend.dart'
    show SequenceWireIssue, nativeSequenceWireCheck;

/// The native wire check's findings against a sequence's wire JSON.
final sequenceWireCheckProvider =
    Provider<List<SequenceWireIssue> Function(String json)>(
      (ref) => nativeSequenceWireCheck,
      name: 'sequenceWireCheckProvider',
    );

/// [issue] as one of `SequenceValidationException.toJsonBody`'s `issues`
/// entries.
Map<String, Object?> sequenceWireIssueJson(SequenceWireIssue issue) => {
  'severity': issue.isError ? 'error' : 'warning',
  'category': 'targets',
  'title': issue.title,
  'description': issue.description,
  'code': issue.code,
  if (issue.affectedNodeId != null) 'affectedNodeId': issue.affectedNodeId,
  if (issue.resolutionHint != null) 'resolutionHint': issue.resolutionHint,
};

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
    'issues': issues.map(sequenceWireIssueJson).toList(growable: false),
  };
}
