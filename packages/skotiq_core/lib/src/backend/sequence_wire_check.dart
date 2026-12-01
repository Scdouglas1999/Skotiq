import 'package:skotiq_bridge/skotiq_bridge.dart'
    show NativeBridge, apiSequencerCheckWireJson;

/// One finding of the native wire check (`skotiq_sequencer::wire_check`)
/// against a sequence's wire JSON.
class SequenceWireIssue {
  final bool isError;
  final String title;
  final String description;
  final String code;
  final String? affectedNodeId;
  final String? resolutionHint;

  const SequenceWireIssue({
    required this.isError,
    required this.title,
    required this.description,
    required this.code,
    this.affectedNodeId,
    this.resolutionHint,
  });
}

/// The native wire check's findings against [json], in this process's
/// native library.
List<SequenceWireIssue> nativeSequenceWireCheck(String json) {
  NativeBridge.requireNative('check a sequence before loading it');
  return [
    for (final issue in apiSequencerCheckWireJson(json: json))
      SequenceWireIssue(
        isError: issue.isError,
        title: issue.title,
        description: issue.description,
        code: issue.code,
        affectedNodeId: issue.affectedNodeId,
        resolutionHint: issue.resolutionHint,
      ),
  ];
}
