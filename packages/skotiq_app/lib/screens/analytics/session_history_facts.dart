import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart' show allDbImagesProvider;
// kReadoutUnknown: the one em dash the design system spells, so a screen
// never invents its own way of saying "not known".
import 'package:skotiq_ui/skotiq_ui.dart' show kReadoutUnknown;

/// From the first capture to the last, for frames taken outside any session
/// (the Quick captures bucket); an em dash with fewer than two.
String captureSpanLabel(Iterable<DateTime> capturedAt) {
  final times = capturedAt.toList()..sort();
  if (times.length < 2) return kReadoutUnknown;
  final span = times.last.difference(times.first);
  if (span.inHours >= 48) return '${(span.inHours / 24).round()} days';
  return DurationFormat.of(span, style: DurationStyle.coarse);
}

/// Newest frame timestamp per session id.
///
/// Derived from [allDbImagesProvider] rather than a dedicated aggregate so the
/// same map is available in remote mode (where the images are polled from the
/// host) and so the History list and the Session tab read one source.
final lastFrameBySessionProvider = Provider<Map<int, DateTime>>((ref) {
  final images =
      ref.watch(allDbImagesProvider).valueOrNull ?? const <DbCapturedImage>[];
  final byId = <int, DateTime>{};
  for (final image in images) {
    final sessionId = image.sessionId;
    if (sessionId == null) continue;
    final current = byId[sessionId];
    if (current == null || image.capturedAt.isAfter(current)) {
      byId[sessionId] = image.capturedAt;
    }
  }
  return byId;
});

/// What the culling decided about one session's LIGHT frames.
///
/// `imaging_sessions.successful_exposures` answers a different question — how
/// many frames the CAMERA returned — so a night whose every sub was thrown away
/// still counts them all there. The verdict lives in
/// `captured_images.is_accepted`, and this is the History list's reading of it.
class SessionFrameGrading {
  const SessionFrameGrading({required this.accepted, required this.rejected});

  final int accepted;
  final int rejected;

  int get graded => accepted + rejected;
}

/// Accepted and rejected light frames per session id, or null while the frames
/// have not been read.
///
/// Null rather than an empty map so a caller can tell "this session rejected
/// nothing" from "nobody has looked yet" — printing `0 rejected` over an
/// unread catalogue is the cry-wolf shape the accepted/rejected pair exists to
/// close.
///
/// Derived from [allDbImagesProvider], the same list [lastFrameBySessionProvider]
/// reads, so the History list gains the verdict without a second query per row
/// and remote mode gets it from the host's polled catalogue for free.
/// Calibration frames are excluded: they are never graded, so counting them
/// would inflate `accepted` with darks and flats nobody culled.
final gradingBySessionProvider = Provider<Map<int, SessionFrameGrading>?>((
  ref,
) {
  final images = ref.watch(allDbImagesProvider).valueOrNull;
  if (images == null) return null;
  final accepted = <int, int>{};
  final rejected = <int, int>{};
  for (final image in images) {
    final sessionId = image.sessionId;
    if (sessionId == null || !image.isLight) continue;
    final bucket = image.isAccepted ? accepted : rejected;
    bucket[sessionId] = (bucket[sessionId] ?? 0) + 1;
  }
  return {
    for (final id in {...accepted.keys, ...rejected.keys})
      id: SessionFrameGrading(
        accepted: accepted[id] ?? 0,
        rejected: rejected[id] ?? 0,
      ),
  };
});
