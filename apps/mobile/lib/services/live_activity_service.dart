import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:skotiq_core/utils.dart';

/// Thrown when the caller invokes the Live Activity service on a platform
/// that does not (and cannot) support it.
///
/// Thrown rather than no-op so a caller reaching this service from desktop or
/// Android code fails visibly instead of silently believing it started a Live
/// Activity.
class LiveActivityUnsupportedPlatformException implements Exception {
  LiveActivityUnsupportedPlatformException(this.message);

  final String message;

  @override
  String toString() => 'LiveActivityUnsupportedPlatformException: $message';
}

/// Host-side bridge to the iOS ActivityKit-backed Live Activity declared in
/// `apps/mobile/ios/SkotiqLiveActivity/`.
///
/// JSON keys passed across the [MethodChannel] mirror
/// `SkotiqLiveActivityAttributes.ContentState` field names 1:1. Touch
/// them only in lockstep with the Swift side; the [MethodChannel] is a
/// black-box JSON pipe, the field names ARE the schema.
///
/// Lifecycle:
///   * [start] requests an activity from ActivityKit and returns the host-
///     assigned `activityId`. Callers keep that id until the activity ends.
///   * [update] pushes a new `ContentState` snapshot.
///   * [end] dismisses the activity. Pass `dismissDate` to delay removal
///     of the lock-screen banner past `now`; defaults to immediate.
///
/// This service is iOS-only. Every method throws
/// [LiveActivityUnsupportedPlatformException] on non-iOS platforms.
class LiveActivityService {
  LiveActivityService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName);

  /// Public for tests that need to spy on the channel directly.
  static const String channelName = _channelName;
  static const String _channelName = 'skotiq/live_activity';

  final MethodChannel _channel;

  /// True iff the host platform can run Live Activities. The host bridge
  /// may further refuse if the user disabled Live Activities in Settings;
  /// we forward the result of `ActivityAuthorizationInfo.areActivitiesEnabled`.
  /// Returns false on non-iOS platforms.
  Future<bool> isSupported() async {
    if (!Platform.isIOS) {
      return false;
    }
    try {
      final result = await _channel.invokeMethod<bool>('isSupported');
      return result ?? false;
    } on PlatformException catch (e, st) {
      Log.error(
        '[LiveActivityService] isSupported failed: ${e.message}',
        source: 'LiveActivityService',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  /// Start a new Live Activity for the given sequence.
  ///
  /// Returns the host-assigned activity id; pass it back to [update] /
  /// [end]. Throws a [PlatformException] from the host bridge if
  /// ActivityKit refuses (quota exhausted, disabled in Settings, missing
  /// widget extension).
  Future<String> start({
    required String sequenceId,
    required String targetName,
    required LiveActivityState state,
  }) async {
    _assertIos('start');
    final activityId = await _channel.invokeMethod<String>('start', {
      'sequenceId': sequenceId,
      'targetName': targetName,
      ...state.toArgs(),
    });
    if (activityId == null || activityId.isEmpty) {
      throw PlatformException(
        code: 'invalid_host_response',
        message:
            'LiveActivityService.start: host returned no activityId. '
            'This indicates a host/Dart contract mismatch.',
      );
    }
    return activityId;
  }

  /// Push a new content-state snapshot for [activityId]. Apple's
  /// `Activity.update(_:)` takes a complete state, so every field is sent.
  Future<void> update(String activityId, LiveActivityState state) async {
    _assertIos('update');
    await _channel.invokeMethod<void>('update', {
      'activityId': activityId,
      ...state.toArgs(),
    });
  }

  /// End the activity identified by [activityId].
  ///
  /// If [dismissDate] is provided, the lock-screen banner stays visible
  /// until that wall-clock time before being removed (Apple caps this at
  /// ~4 hours from now). A final [state] shows the run's outcome on the
  /// last lock-screen frame; its null fields are left out.
  Future<void> end(
    String activityId, {
    DateTime? dismissDate,
    LiveActivityState? state,
  }) async {
    _assertIos('end');
    final args = <String, dynamic>{'activityId': activityId};
    if (dismissDate != null) {
      args['dismissDate'] = dismissDate.millisecondsSinceEpoch;
    }
    if (state != null) {
      args.addAll(state.toArgs()..removeWhere((_, value) => value == null));
    }
    await _channel.invokeMethod<void>('end', args);
  }

  void _assertIos(String method) {
    if (!Platform.isIOS) {
      throw LiveActivityUnsupportedPlatformException(
        'LiveActivityService.$method called on '
        '${Platform.operatingSystem} — Live Activities are iOS-only.',
      );
    }
  }
}

/// The Live Activity's content state (`SkotiqLiveActivityAttributes.
/// ContentState` on the Swift side; the argument keys are its field names).
class LiveActivityState {
  const LiveActivityState({
    required this.framesCompleted,
    required this.framesTotal,
    required this.elapsedSeconds,
    this.estimatedRemainingSeconds,
    required this.currentFilter,
    this.currentHfr,
    required this.currentNodeName,
    required this.jobState,
  });

  final int framesCompleted;
  final int framesTotal;
  final int elapsedSeconds;
  final int? estimatedRemainingSeconds;
  final String currentFilter;
  final double? currentHfr;
  final String currentNodeName;
  final String jobState;

  Map<String, Object?> toArgs() => {
    'framesCompleted': framesCompleted,
    'framesTotal': framesTotal,
    'elapsedSeconds': elapsedSeconds,
    'estimatedRemainingSeconds': estimatedRemainingSeconds,
    'currentFilter': currentFilter,
    'currentHfr': currentHfr,
    'currentNodeName': currentNodeName,
    'jobState': jobState,
  };
}
