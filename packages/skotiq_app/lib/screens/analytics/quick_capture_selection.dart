import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/database.dart' show ImagingSession;
import 'package:skotiq_core/providers.dart';

/// The session-picker entry that means "the frames shot outside any session".
///
/// A sentinel id gives the picker a third state, distinct from "auto" (follow
/// the live session, else the newest on record). Negative so it cannot collide
/// with `imaging_sessions.id`, a positive autoincrement key. Shared by the
/// Session, Science and Diagnostics pickers so the three cannot drift apart.
const int kQuickCaptureSessionSelection = -1;

/// What every picker calls that entry. One string, so a user who learns it on
/// Diagnostics recognizes it on Session and Science.
const String kQuickCaptureSessionLabel = 'Quick captures (no session)';

/// The session the operator picked in an Analytics picker (Session, Science,
/// Diagnostics), [kQuickCaptureSessionSelection], or null for each tab's own
/// default. One pick for the three, so moving between tabs keeps the night.
final analyticsSessionPickProvider = StateProvider<int?>((ref) => null);

/// The session an Analytics tab shows, or null for the quick captures.
///
/// One rule for the Session and Science tabs: a [pick] among [sessions] wins,
/// then the live session, then the [defaultSessionId] the Science tab opens
/// on, then the newest session on record. A [kQuickCaptureSessionSelection]
/// pick shows the quick captures whatever else is there.
int? _sessionInView({
  required int? pick,
  required List<ImagingSession> sessions,
  required int? liveSessionId,
  required int? defaultSessionId,
}) {
  if (pick == kQuickCaptureSessionSelection) return null;
  final picked = sessions.any((session) => session.id == pick) ? pick : null;
  return picked ??
      liveSessionId ??
      defaultSessionId ??
      sessions.firstOrNull?.id;
}

/// The session the Analytics Session and Science tabs show, and what their
/// pickers mark as chosen.
class AnalyticsSessionInView {
  const AnalyticsSessionInView({
    required this.sessionId,
    required this.quickCapturesPinned,
  });

  /// The session on screen, or null for the quick captures.
  final int? sessionId;

  /// Whether the operator picked the quick captures.
  final bool quickCapturesPinned;

  /// What the session picker shows as chosen.
  int? get selectionId =>
      quickCapturesPinned ? kQuickCaptureSessionSelection : sessionId;
}

/// The one session-in-view rule for the Analytics tabs, over the shared pick,
/// the recorded sessions, the live session and the Science tab's default.
final analyticsSessionInViewProvider = Provider<AnalyticsSessionInView>((ref) {
  final pick = ref.watch(analyticsSessionPickProvider);
  return AnalyticsSessionInView(
    sessionId: _sessionInView(
      pick: pick,
      sessions: ref.watch(allSessionsProvider).valueOrNull ??
          const <ImagingSession>[],
      liveSessionId:
          ref.watch(sessionStateProvider.select((state) => state.dbSessionId)),
      defaultSessionId: ref.watch(scienceDefaultSessionProvider).valueOrNull,
    ),
    quickCapturesPinned: pick == kQuickCaptureSessionSelection,
  );
});
