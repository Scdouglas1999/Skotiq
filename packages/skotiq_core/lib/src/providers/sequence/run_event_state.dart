// The run grader's verdicts and the sky-brightness exposure decisions, as the
// run reports them.
//
// Both come from the backend's typed sequencer events (`FrameAccepted` /
// `FrameRejected`, `ExposureAdjusted`), which a linked client receives from
// its host as well. A run's `Started` clears them; a change of host clears
// them too, since one host's run says nothing about another's.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        EventPayload_Sequencer,
        SequencerEvent,
        SequencerEvent_ExposureAdjusted,
        SequencerEvent_Started;

import '../../backend/bridge_event_codec.dart';
import '../../backend/roles/diagnostics_backend.dart';
import '../../models/backend/backend_types.dart' show SkotiqEvent;
import '../../models/sequence/adaptive_exposure_event.dart';
import '../../services/frame_quality_assessment_service.dart'
    show FrameGradeEvent, FrameGradeRunSummary;
import '../backend_provider.dart' show diagnosticsBackendProvider;

/// State built from the sequencer events of the current run.
abstract class _RunEventNotifier<T> extends StateNotifier<T> {
  _RunEventNotifier(this._ref, this._initial) : super(_initial) {
    _follow(_ref.read(diagnosticsBackendProvider), clear: false);
    _backendSubscription = _ref.listen<DiagnosticsBackend>(
      diagnosticsBackendProvider,
      (previous, next) {
        if (!identical(previous, next)) _follow(next, clear: true);
      },
    );
  }

  final Ref _ref;
  final T _initial;
  StreamSubscription<SkotiqEvent>? _subscription;
  ProviderSubscription<DiagnosticsBackend>? _backendSubscription;
  int _generation = 0;

  void _follow(DiagnosticsBackend backend, {required bool clear}) {
    final generation = ++_generation;
    final previous = _subscription;
    // The backend changes while other providers rebuild from it, and a
    // provider may not change another during its build: clear on the next
    // microtask, unless a later change has already taken over.
    if (clear) {
      scheduleMicrotask(() {
        if (mounted && generation == _generation) state = _initial;
      });
    }
    _subscription = backend.eventStream.listen((event) {
      if (generation != _generation) return;
      final payload = typedEventFromWire(event)?.payload;
      if (payload is! EventPayload_Sequencer) return;
      if (payload.field0 is SequencerEvent_Started) {
        state = _initial;
        return;
      }
      onRunEvent(payload.field0);
    });
    previous?.cancel();
  }

  void onRunEvent(SequencerEvent event);

  @override
  void dispose() {
    _generation++;
    _subscription?.cancel();
    _backendSubscription?.close();
    super.dispose();
  }
}

class _GradingNotifier extends _RunEventNotifier<FrameGradeRunSummary> {
  _GradingNotifier(Ref ref) : super(ref, FrameGradeRunSummary.empty);

  @override
  void onRunEvent(SequencerEvent event) {
    final grade = FrameGradeEvent.fromEvent(event);
    if (grade == null) return;
    // The event carries the run's own running counts.
    state = FrameGradeRunSummary(
      accepted: grade.acceptedTotal,
      rejected: grade.rejectedTotal,
      consecutiveRejects: grade.consecutiveRejects,
      lastReject: grade.isReject ? grade : state.lastReject,
    );
  }

  /// The host's verdicts so far, for a linked client that joined mid-run;
  /// the run's next frame event carries on from them.
  void applyHost(FrameGradeRunSummary summary) => state = summary;
}

/// The run grader's verdicts so far in this run.
final runGradingProvider =
    StateNotifierProvider<_GradingNotifier, FrameGradeRunSummary>(
      _GradingNotifier.new,
    );

class _AdaptiveExposureNotifier
    extends _RunEventNotifier<AdaptiveExposureEvent?> {
  _AdaptiveExposureNotifier(Ref ref) : super(ref, null);

  @override
  void onRunEvent(SequencerEvent event) {
    if (event is SequencerEvent_ExposureAdjusted) {
      state = AdaptiveExposureEvent.fromEvent(event);
    }
  }
}

/// The newest sky-brightness exposure decision of this run, or null before
/// the first.
final runAdaptiveExposureProvider =
    StateNotifierProvider<_AdaptiveExposureNotifier, AdaptiveExposureEvent?>(
      _AdaptiveExposureNotifier.new,
    );
