import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:flutter/foundation.dart' show protected, visibleForTesting;

import 'command_action_result.dart';
import 'goto_altitude_check.dart';
import 'move_with_silent_guider.dart';

final mountCommandServiceProvider = Provider((ref) {
  final backend = ref.watch(deviceBackendProvider);
  final deviceService = ref.watch(deviceServiceProvider);
  final service = MountCommandService(
    ref,
    backend: backend,
    deviceService: deviceService,
  );
  ref.onDispose(service.dispose);
  return service;
});

/// A held jog is stopped unconditionally after this long. A MoveAxis that never
/// receives its matching stop drives the mount into the pier, so a dropped
/// pointer-up (a crashed frame, a widget torn down mid-press) must not leave the
/// axis running.
const Duration kMountJogMaxHold = Duration(seconds: 30);

/// An axis moving by hand until [release] completes.
class _HeldJog {
  _HeldJog(this.watchdog);

  final Completer<void> release = Completer<void>();
  final Timer watchdog;
  late final Future<void> done;
}

/// The mount commands every screen sends, one at a time, each answering with
/// a [CommandActionResult] the screen shows.
class MountCommandService {
  final Ref _ref;
  final DeviceBackend _backend;
  final DeviceService _deviceService;
  bool _commandInFlight = false;
  _HeldJog? _jog;

  /// A GoTo altitude question is on screen; a second GoTo (the phone's
  /// gyroscope pointing, a second press) does not stack another.
  bool _altitudeQuestionOpen = false;

  MountCommandService(
    this._ref, {
    DeviceBackend? backend,
    DeviceService? deviceService,
  })  : _backend = backend ?? _ref.read(deviceBackendProvider),
        _deviceService = deviceService ?? _ref.read(deviceServiceProvider);

  MountState get _mountState => _ref.read(mountStateProvider);

  String? get _connectedMountId {
    final mount = _mountState;
    if (mount.connectionState != DeviceConnectionState.connected ||
        mount.deviceId == null ||
        mount.deviceId!.isEmpty) {
      return null;
    }
    return mount.deviceId;
  }

  bool get isConnected => _connectedMountId != null;

  /// Why the run refuses a GoTo now, or null when it admits one.
  String? get slewRefusal =>
      manualCommandRefusal(_ref.read, RigActivity.slew)?.message;

  Future<MountCapabilities> _getCapabilities(String deviceId) async {
    final capabilities = await _backend.getMountCapabilities(deviceId);
    if (capabilities == null) {
      throw StateError(
        'Mount capabilities are unavailable; command was not sent',
      );
    }
    return capabilities;
  }

  bool _isStillConnectedTo(String deviceId) => _connectedMountId == deviceId;

  Future<CommandActionResult> _runExclusive(
    Future<CommandActionResult> Function(String deviceId) command,
  ) async {
    final deviceId = _connectedMountId;
    if (deviceId == null) {
      return const CommandActionResult.failure('No mount connected');
    }
    if (_commandInFlight) {
      return const CommandActionResult.failure(
        'Another mount command is already in progress',
      );
    }

    _commandInFlight = true;
    try {
      final result = await command(deviceId);
      return _connectionChanged(deviceId) ?? result;
    } finally {
      _commandInFlight = false;
    }
  }

  CommandActionResult? _connectionChanged(String deviceId) {
    if (_isStillConnectedTo(deviceId) &&
        identical(_ref.read(deviceBackendProvider), _backend) &&
        identical(_ref.read(deviceServiceProvider), _deviceService)) {
      return null;
    }
    return const CommandActionResult.failure(
      'Mount connection changed while the command was in progress',
    );
  }

  String? _equatorialCoordinateError(double ra, double dec) {
    if (!ra.isFinite || ra < 0 || ra >= 24) {
      return 'Right ascension must be between 0 (inclusive) and 24 hours (exclusive)';
    }
    if (!dec.isFinite || dec < -90 || dec > 90) {
      return 'Declination must be between -90 and +90 degrees';
    }
    return null;
  }

  Future<CommandActionResult> togglePark() async {
    return _runExclusive((deviceId) async {
      final unparkRequested = _mountState.isParked;
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        if (unparkRequested) {
          if (!capabilities.canUnpark) {
            return const CommandActionResult.failure(
              'This mount reports that unpark is unsupported',
            );
          }
          await _deviceService.unparkMount();
        } else {
          if (!capabilities.canPark) {
            return const CommandActionResult.failure(
              'This mount reports that park is unsupported',
            );
          }
          await _deviceService.parkMount();
        }
        return CommandActionResult.ok;
      } catch (e) {
        final operation = unparkRequested ? 'unpark' : 'park';
        return CommandActionResult.failure(
            'Failed to $operation mount: ${userFacingError(e)}');
      }
    });
  }

  Future<CommandActionResult> park() async {
    return _runExclusive((deviceId) async {
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        if (!capabilities.canPark) {
          return const CommandActionResult.failure(
            'This mount reports that park is unsupported',
          );
        }
        await _deviceService.parkMount();
        return CommandActionResult.ok;
      } catch (e) {
        return CommandActionResult.failure(
            'Failed to park mount: ${userFacingError(e)}');
      }
    });
  }

  /// Ends the imaging session, then parks the mount when [park] is set.
  ///
  /// Throws when the session does not end. Answers the park's result, or null
  /// when no park was asked.
  Future<CommandActionResult?> endSessionThenPark({required bool park}) async {
    await _ref.read(sessionStateProvider.notifier).endSession();
    if (!park) return null;
    final logger = _ref.read(loggingServiceProvider);
    try {
      logger.info('[Imaging] Parking mount after session end...',
          source: 'CapturePanel');
      final result = await this.park();
      if (result.isSuccess) {
        logger.info('[Imaging] Mount parked successfully',
            source: 'CapturePanel');
      } else {
        logger.warning('[Imaging] Mount park failed: ${result.message}',
            source: 'CapturePanel');
      }
      return result;
    } catch (e) {
      logger.error('[Imaging] Session ended but mount park failed: $e',
          source: 'CapturePanel', fields: {'error': e.toString()});
      return CommandActionResult.failure(
          'Session ended, but parking failed: ${userFacingError(e)}');
    }
  }

  Future<CommandActionResult> unpark() async {
    return _runExclusive((deviceId) async {
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        if (!capabilities.canUnpark) {
          return const CommandActionResult.failure(
            'This mount reports that unpark is unsupported',
          );
        }
        await _deviceService.unparkMount();
        return CommandActionResult.ok;
      } catch (e) {
        return CommandActionResult.failure(
            'Failed to unpark mount: ${userFacingError(e)}');
      }
    });
  }

  /// Slews the mount to the specified RA/Dec coordinates.
  ///
  /// Completes when the slew is over, not when the driver accepts it: a
  /// success means the mount stopped on the target, and a slew that was
  /// aborted, stopped short or never started is a failure saying which.
  ///
  /// When the guider does not answer the host refuses the GoTo; the operator
  /// is asked once whether to move anyway ([moveWithSilentGuiderAskProvider]).
  ///
  /// A target below the horizon or the site's altitude floor is asked about
  /// once first ([confirmGoToAltitude]); [targetName] names it there. A
  /// caller that [alwaysConfirms] (a tap on the sky, the toolbar's Slew) asks
  /// for every GoTo, and that one question carries the warning when there is
  /// one.
  Future<CommandActionResult> slewTo(
    double ra,
    double dec, {
    bool showFeedback = true,
    String? targetName,
    bool alwaysConfirms = false,
  }) async {
    final coordinateError = _equatorialCoordinateError(ra, dec);
    if (coordinateError != null) {
      return CommandActionResult.failure(coordinateError);
    }
    if (!isConnected) {
      return const CommandActionResult.failure('No mount connected');
    }
    final held = slewRefusal;
    if (held != null) return CommandActionResult.failure(held);
    final refused = await confirmGoToAltitude(
      ra,
      dec,
      targetName: targetName,
      alwaysConfirms: alwaysConfirms,
    );
    if (refused != null) return refused;
    return sendSlew(ra, dec, showFeedback: showFeedback);
  }

  /// Asks the operator once when a GoTo to [ra]/[dec] points below the
  /// horizon or the site's altitude floor ([goToAltitudeAskProvider]), or for
  /// every GoTo when the caller [alwaysConfirms]. Null when the GoTo may go:
  /// nothing needed asking (the target is above the floor, or no site is set
  /// so there is no altitude to judge) or the operator said go. Otherwise the
  /// result to report. Settings that cannot be read refuse the GoTo, since a
  /// configured site cannot be told apart from none.
  Future<CommandActionResult?> confirmGoToAltitude(
    double ra,
    double dec, {
    String? targetName,
    bool alwaysConfirms = false,
  }) async {
    try {
      await _ref.read(appSettingsProvider.future);
    } catch (error) {
      _ref.read(loggingServiceProvider).warning(
            'GoTo refused: the site could not be read to judge the target '
            'altitude: $error',
            source: 'MountCommandService',
          );
      return const CommandActionResult.failure(
        'Unable to verify target altitude because settings could not be '
        'loaded. Slew was not sent.',
      );
    }
    final site = _ref.read(appObserverLocationProvider);
    final floor = _ref.read(altitudeFloorProvider);
    final verdict = site == null
        ? null
        : judgeGoToAltitude(
            raHours: ra,
            decDeg: dec,
            site: site,
            floor: floor,
            atUtc: _ref.read(clockProvider).nowUtc(),
          );
    final clear = verdict == null || verdict.kind == GoToAltitudeKind.clear;
    if (clear && !alwaysConfirms) return null;
    if (_altitudeQuestionOpen) {
      return const CommandActionResult.failure(
        'A GoTo below the horizon is already waiting for an answer',
        feedbackType: CommandFeedbackType.warning,
      );
    }
    _altitudeQuestionOpen = true;
    try {
      final go = await _ref.read(goToAltitudeAskProvider)(
        GoToAltitudeQuestion(
          verdict: verdict,
          floorFollowsHorizon: floor.followsHorizon,
          targetName: targetName,
        ),
      );
      return go ? null : const CommandActionResult.declined();
    } finally {
      _altitudeQuestionOpen = false;
    }
  }

  /// Sends the GoTo the operator agreed to and waits for the slew to end.
  @protected
  @visibleForTesting
  Future<CommandActionResult> sendSlew(
    double ra,
    double dec, {
    bool showFeedback = true,
  }) {
    return _runExclusive((deviceId) async {
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        if (!capabilities.canSlew && !capabilities.canSlewAsync) {
          return const CommandActionResult.failure(
            'This mount reports that GoTo slewing is unsupported',
          );
        }
        try {
          await _deviceService.slewMountToCoordinates(ra, dec);
        } on GuiderNotAnsweringException {
          if (!await _ref.read(moveWithSilentGuiderAskProvider)()) {
            return const CommandActionResult.failure(
              GuiderNotAnsweringException.message,
            );
          }
          final changed = _connectionChanged(deviceId);
          if (changed != null) return changed;
          _ref.read(guiderSilentMoveAcceptedProvider.notifier).state = true;
          await _deviceService.slewMountToCoordinates(ra, dec);
        }
        if (showFeedback) {
          return const CommandActionResult.success(message: 'Slew complete');
        }
        return CommandActionResult.ok;
      } on MountSlewException catch (e) {
        return CommandActionResult.failure(e.message);
      } on RigHeld catch (e) {
        return CommandActionResult.failure(e.message);
      } catch (e) {
        return CommandActionResult.failure(
            'Slew failed: ${userFacingError(e)}');
      }
    });
  }

  /// Aborts any current slew operation, including a home in progress.
  ///
  /// The panic button does NOT take the one-command-at-a-time slot: a slew or
  /// a home holds that slot for as long as the mount is moving, which is
  /// exactly when abort is pressed. Queued behind it, abort was refused with
  /// "Another mount command is already in progress".
  Future<CommandActionResult> abortSlew({bool showFeedback = true}) async {
    final deviceId = _connectedMountId;
    if (deviceId == null) {
      return const CommandActionResult.failure('No mount connected');
    }
    try {
      final capabilities = await _getCapabilities(deviceId);
      final changed = _connectionChanged(deviceId);
      if (changed != null) return changed;
      if (!capabilities.canAbortSlew) {
        return const CommandActionResult.failure(
          'This mount reports that aborting a slew is unsupported',
        );
      }
      await _deviceService.abortMountSlew();
      if (showFeedback) {
        return const CommandActionResult.success(message: 'Mount slew aborted');
      }
      return CommandActionResult.ok;
    } catch (e) {
      return CommandActionResult.failure(
          'Failed to abort slew: ${userFacingError(e)}');
    }
  }

  Future<CommandActionResult> setTracking(bool enabled) async {
    return _runExclusive((deviceId) async {
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        if (!capabilities.canSetTracking) {
          return const CommandActionResult.failure(
            'This mount reports that tracking control is unsupported',
          );
        }
        await _deviceService.setMountTracking(enabled);
        return CommandActionResult.ok;
      } catch (e) {
        return CommandActionResult.failure(
            'Failed to set tracking: ${userFacingError(e)}');
      }
    });
  }

  Future<CommandActionResult> toggleTracking() async {
    if (!isConnected) {
      return const CommandActionResult.failure('No mount connected');
    }
    return setTracking(!_mountState.isTracking);
  }

  /// Sets the mount tracking rate after validating the driver's advertised
  /// capability and supported-rate list.
  Future<CommandActionResult> setTrackingRate(TrackingRate rate) async {
    return _runExclusive((deviceId) async {
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        if (!capabilities.canSetTrackingRate) {
          return const CommandActionResult.failure(
            'This mount reports that tracking-rate control is unsupported',
          );
        }
        if (!capabilities.supportedTrackingRates.contains(rate)) {
          return CommandActionResult.failure(
            'This mount does not support the ${rate.name} tracking rate',
          );
        }
        await _deviceService.setMountTrackingRate(rate.index);
        return CommandActionResult.ok;
      } catch (e) {
        return CommandActionResult.failure(
            'Failed to set tracking rate: ${userFacingError(e)}');
      }
    });
  }

  Future<CommandActionResult> sync(double ra, double dec) async {
    final coordinateError = _equatorialCoordinateError(ra, dec);
    if (coordinateError != null) {
      return CommandActionResult.failure(coordinateError);
    }
    return _runExclusive((deviceId) async {
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        if (!capabilities.canSync) {
          return const CommandActionResult.failure(
            'This mount reports that coordinate sync is unsupported',
          );
        }
        await _deviceService.syncMountToCoordinates(ra, dec);
        return const CommandActionResult.success(
          message: 'Mount synced to coordinates',
        );
      } catch (e) {
        return CommandActionResult.failure(
            'Sync failed: ${userFacingError(e)}');
      }
    });
  }

  /// Sends the mount to its home position and reports where it ended up.
  ///
  /// Homing is not parking: the mount is left unparked and commandable. A
  /// parked mount is refused with a request to unpark it first, never
  /// unparked silently. The result is a success only once the mount has been
  /// seen to move and stop (see [MountHomeWatcher]); when its driver cannot
  /// report `AtHome` the success says the home is unconfirmed.
  Future<CommandActionResult> findHome() async {
    return _runExclusive((deviceId) async {
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        if (!capabilities.canFindHome) {
          return const CommandActionResult.failure(
            'This mount does not have a home position it can find',
          );
        }
        if (_mountState.isParked) {
          return const CommandActionResult.failure(homeWhileParkedMessage);
        }
        final outcome = await _deviceService.findMountHome();
        return switch (outcome) {
          MountHomeOutcome.confirmed => const CommandActionResult.success(
              message: 'Mount is at home',
            ),
          MountHomeOutcome.unconfirmed => const CommandActionResult.success(
              message: homeUnconfirmedMessage,
            ),
        };
      } on MountHomeException catch (e) {
        return CommandActionResult.failure(e.message);
      } catch (e) {
        return CommandActionResult.failure(
            'Home failed: ${userFacingError(e)}');
      }
    });
  }

  /// Stores the mount's current position as its park position.
  ///
  /// Nothing moves and the mount is not parked. Refused when the driver
  /// cannot set park or the mount is moving.
  Future<CommandActionResult> setParkHere() async {
    return _runExclusive((deviceId) async {
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        final unavailable = setParkUnavailableReason(
          mountState: _mountState,
          isConnected: true,
          canSetPark: capabilities.canSetPark,
        );
        if (unavailable != null) {
          return CommandActionResult.failure(unavailable);
        }
        await _deviceService.setMountParkHere();
        return const CommandActionResult.success(
          message: 'Park position set to where the mount is pointing',
        );
      } catch (e) {
        return CommandActionResult.failure(
            'Set park failed: ${userFacingError(e)}');
      }
    });
  }

  /// Why Set park cannot be pressed right now, or null when it can.
  static String? setParkUnavailableReason({
    required MountState mountState,
    required bool isConnected,
    required bool canSetPark,
  }) {
    if (!isConnected) return 'Connect a mount to set its park position.';
    if (!canSetPark) {
      return 'This mount cannot store a park position from the app.';
    }
    if (mountState.isSlewing || mountState.isHoming) {
      return 'Wait for the mount to stop moving.';
    }
    return null;
  }

  /// Why Home cannot be pressed right now, or null when it can.
  ///
  /// Every Home control (Imaging › Mount, the Equipment mount card) gates on
  /// this, so they refuse for the same reasons in the same words.
  static String? homeUnavailableReason({
    required MountState mountState,
    required bool isConnected,
    required bool canFindHome,
  }) {
    if (!isConnected) return 'Connect a mount to send it home.';
    if (!canFindHome) return 'This mount does not have a home position.';
    if (mountState.isParked) return 'Unpark the mount before sending it home.';
    if (mountState.isHoming) return 'The mount is on its way home.';
    if (mountState.isSlewing) return 'Wait for the mount to stop moving.';
    return null;
  }

  static const String homeWhileParkedMessage =
      'The mount is parked. Unpark it before sending it home.';

  /// The success message for a home whose driver cannot report `AtHome`.
  static const String homeUnconfirmedMessage =
      'The mount moved and stopped, but its driver cannot confirm it is at home';

  /// Moves [axis] at [rate] degrees a second (the mount's rate [rateIndex])
  /// until [stopJog], or for at most [kMountJogMaxHold], when [onWatchdog]
  /// hears it was stopped. Refused while the run drives the rig; a paused
  /// run is held until the axis is stopped. Answers once the driver took the
  /// move.
  Future<CommandActionResult> startJog({
    required int axis,
    required double rate,
    int? rateIndex,
    void Function()? onWatchdog,
  }) async {
    final deviceId = _connectedMountId;
    if (deviceId == null) {
      return const CommandActionResult.failure('No mount connected');
    }
    final held = slewRefusal;
    if (held != null) return CommandActionResult.failure(held);
    if (_jog != null) {
      return const CommandActionResult.failure(
        'The mount is already moving by hand',
      );
    }
    final moving = Completer<void>();
    late final _HeldJog jog;
    jog = _HeldJog(
      Timer(kMountJogMaxHold, () {
        if (!identical(_jog, jog)) return;
        unawaited(stopJog());
        onWatchdog?.call();
      }),
    );
    _jog = jog;
    jog.done = _deviceService.runManualCommand(RigActivity.slew, () async {
      try {
        await _backend.mountMoveAxis(deviceId, axis, rate,
            rateIndex: rateIndex);
        moving.complete();
        await jog.release.future;
      } finally {
        await _backend.mountMoveAxis(deviceId, axis, 0.0);
      }
    });
    unawaited(
      jog.done.then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          if (!moving.isCompleted) moving.completeError(error, stack);
        },
      ),
    );
    try {
      await moving.future;
      return CommandActionResult.ok;
    } catch (error) {
      jog.watchdog.cancel();
      if (identical(_jog, jog)) _jog = null;
      return CommandActionResult.failure(
        error is RigHeld ? error.message : userFacingError(error),
      );
    }
  }

  /// Stops the axis [startJog] moved, on the mount and backend that took the
  /// start. Never refused; nothing to stop is a success.
  Future<CommandActionResult> stopJog() async {
    final jog = _jog;
    if (jog == null) return CommandActionResult.ok;
    _jog = null;
    jog.watchdog.cancel();
    if (!jog.release.isCompleted) jog.release.complete();
    try {
      await jog.done;
      return CommandActionResult.ok;
    } catch (error) {
      return CommandActionResult.failure(userFacingError(error));
    }
  }

  /// Stops a held jog: the service is going away with the backend it used.
  void dispose() {
    if (_jog != null) unawaited(stopJog());
  }

  Future<CommandActionResult> pulseGuide(
    String direction, {
    int durationMs = 500,
  }) async {
    final normalizedDirection = direction.toLowerCase();
    if (!const {
      'north',
      'south',
      'east',
      'west',
    }.contains(normalizedDirection)) {
      return const CommandActionResult.failure(
        'Pulse direction must be north, south, east, or west',
      );
    }
    if (durationMs <= 0) {
      return const CommandActionResult.failure(
        'Pulse duration must be greater than zero',
      );
    }

    return _runExclusive((deviceId) async {
      try {
        final capabilities = await _getCapabilities(deviceId);
        final changed = _connectionChanged(deviceId);
        if (changed != null) return changed;
        if (!capabilities.canPulseGuide) {
          return const CommandActionResult.failure(
            'This mount reports that pulse guiding is unsupported',
          );
        }
        final minMs = capabilities.minPulseGuideMs;
        final maxMs = capabilities.maxPulseGuideMs;
        if (minMs != null && durationMs < minMs) {
          return CommandActionResult.failure(
            'Pulse duration must be at least ${minMs.ceil()} ms for this mount',
          );
        }
        if (maxMs != null && durationMs > maxMs) {
          return CommandActionResult.failure(
            'Pulse duration must be at most ${maxMs.floor()} ms for this mount',
          );
        }
        await _deviceService.pulseGuidMount(
          direction: normalizedDirection,
          durationMs: durationMs,
        );
        return CommandActionResult.ok;
      } catch (e) {
        return CommandActionResult.failure(
            'Pulse guide failed: ${userFacingError(e)}');
      }
    });
  }
}
