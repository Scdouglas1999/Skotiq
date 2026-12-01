import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';

/// The active profile's newest polar alignment on record, as the history
/// changes: a run that just finished shows without a reload.
///
/// Null while the history loads, when it cannot be read, and when the
/// profile has none.
final lastPolarAlignmentOfProfileProvider =
    Provider<({double errorArcsec, DateTime completedAt})?>((ref) {
  final profileId =
      ref.watch(activeEquipmentProfileProvider.select((p) => p?.id));
  final last = ref
      .watch(polarAlignmentHistoryStreamProvider(profileId))
      .valueOrNull
      ?.firstOrNull;
  if (last == null) return null;
  return (errorArcsec: last.finalTotalError, completedAt: last.completedAt);
});
