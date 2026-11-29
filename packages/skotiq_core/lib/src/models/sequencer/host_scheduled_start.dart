import 'package:skotiq_remote_protocol/codec.dart';

/// Parses the `at` field of the host's scheduled-start payload (the
/// `/api/night/scheduled-start` answers and the runtime channel).
DateTime? parseHostScheduledStart(Object? at) => at is String && at.isNotEmpty
    ? tryParseInstant(at, offsetless: Offsetless.local)?.toUtc()
    : null;
