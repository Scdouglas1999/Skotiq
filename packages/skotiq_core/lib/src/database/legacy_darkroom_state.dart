import 'dart:convert';

import 'epoch_seconds.dart';

/// One `darkroom_jobs` row made from a `darkroom_state` document.
class LegacyDarkroomJobRow {
  const LegacyDarkroomJobRow({
    required this.kind,
    required this.state,
    required this.createdAt,
    required this.payloadJson,
    this.startedAt,
    this.finishedAt,
    this.note,
    this.errorText,
  });

  final String kind;
  final String state;
  final int createdAt;
  final int? startedAt;
  final int? finishedAt;
  final String? note;
  final String? errorText;
  final String payloadJson;

  static const columns = [
    'kind',
    'state',
    'created_at',
    'started_at',
    'finished_at',
    'note',
    'error_text',
    'payload_json',
  ];

  List<Object?> get values => [
    kind,
    state,
    createdAt,
    startedAt,
    finishedAt,
    note,
    errorText,
    payloadJson,
  ];
}

/// The `darkroom_jobs` rows schema 78 makes of the `darkroom_state` document
/// [value] stored under [key], for the upgrade and for a backup written
/// before it. Up to schema 77 the master builds were one document under
/// `build_jobs.v1` (`current`, `held`, `recent`) and the night-end runs one
/// under `night_end_runs.v1` (`runs`); any other key had no reader.
///
/// The keys and stage names are written out rather than read from the build
/// and run models: this must read tomorrow what was written yesterday. Each
/// entry is copied as it is into the row's payload; an entry the app could
/// not have read back (no parseable `startedAt`, an unknown stage) is left
/// out, as the app's own restore left it out.
List<LegacyDarkroomJobRow> darkroomJobRowsOfLegacyState(
  String key,
  String value,
) {
  final Object? document;
  try {
    document = jsonDecode(value);
  } on FormatException {
    return const [];
  }
  if (document is! Map) return const [];
  switch (key) {
    case 'build_jobs.v1':
      return [
        if (_build('current', document['current']) case final row?) row,
        for (final place in const ['held', 'recent'])
          for (final entry in _list(document[place]))
            if (_build(place, entry) case final row?) row,
      ];
    case 'night_end_runs.v1':
      return [
        for (final entry in _list(document['runs']))
          if (_run(entry) case final row?) row,
      ];
    default:
      return const [];
  }
}

const _buildStates = {
  'framing': 'running',
  'awaitingReview': 'queued',
  'building': 'running',
  'exporting': 'running',
  'done': 'done',
  'failed': 'failed',
  'stopped': 'cancelled',
};

List<Object?> _list(Object? value) => value is List ? value : const [];

LegacyDarkroomJobRow? _build(String place, Object? entry) {
  if (entry is! Map || entry['target'] is! String) return null;
  final state = _buildStates[entry['stage']];
  final startedAt = _seconds(entry['startedAt']);
  if (state == null || startedAt == null) return null;
  return LegacyDarkroomJobRow(
    kind: 'build',
    state: state,
    createdAt: startedAt,
    startedAt: startedAt,
    finishedAt: _seconds(entry['finishedAt']),
    note: _text(entry['message']),
    errorText: _text(entry['error']),
    payloadJson: jsonEncode({'place': place, 'job': entry}),
  );
}

LegacyDarkroomJobRow? _run(Object? entry) {
  if (entry is! Map || entry['id'] is! String) return null;
  final startedAt = _seconds(entry['startedAt']);
  if (startedAt == null) return null;
  final finishedAt = _seconds(entry['finishedAt']);
  return LegacyDarkroomJobRow(
    kind: 'night_end',
    state: finishedAt == null ? 'running' : 'done',
    createdAt: startedAt,
    startedAt: startedAt,
    finishedAt: finishedAt,
    note: _text(entry['reason']),
    payloadJson: jsonEncode(entry),
  );
}

String? _text(Object? value) => value is String ? value : null;

int? _seconds(Object? value) {
  if (value is! String) return null;
  final at = DateTime.tryParse(value);
  return at == null ? null : toEpochSeconds(at);
}
