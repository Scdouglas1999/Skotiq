/// Stored names and values schema 80 respells in American English.
///
/// A database or backup written before schema 80 holds the old spelling; the
/// schema 80 upgrade and a backup restore both carry it to the new one. The
/// spellings are written out rather than read from the code that writes them:
/// these steps must do tomorrow what they do today.
library;

/// `app_settings` keys, old to new.
const Map<String, String> kSettingKeysRenamedInV80 = {
  'safety_last_acknowledgement': 'safety_last_acknowledgment',
};

/// `darkroom_jobs.state` values, old to new.
const Map<String, String> kDarkroomJobStatesRenamedInV80 = {
  'cancelled': 'canceled',
};

/// The stored `darkroom_jobs.state` as schema 80 spells it, in SQL.
final String darkroomJobStateInV80Sql = [
  'CASE state',
  for (final MapEntry(:key, :value) in kDarkroomJobStatesRenamedInV80.entries)
    "WHEN '$key' THEN '$value'",
  'ELSE state END',
].join(' ');

/// A backup cell of [table].[column] as schema 80 spells it.
Object? storedCellInV80(String table, String column, Object? value) =>
    table == 'darkroom_jobs' && column == 'state'
    ? kDarkroomJobStatesRenamedInV80[value] ?? value
    : value;
