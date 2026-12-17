import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart' show CameraUse, RigActivity;
import 'package:skotiq_core/providers.dart'
    show RigHeld, cameraUseNow, flatWizardProvider;

import '../validation.dart';

/// The 409 a route gives when [held] holds the rig it needs.
HandlerFailure rigBusy(RigActivity held) => HandlerFailure(
  code: 'rig_busy',
  message: '${held.busy}.',
  statusCode: HttpStatus.conflict,
  details: {'activity': held.name},
);

/// The 409 a manual command gets when the run refuses it.
HandlerFailure commandRefused(RigHeld held) => HandlerFailure(
  code: 'rig_busy',
  message: held.message,
  statusCode: HttpStatus.conflict,
  details: {'activity': held.activity.name, 'command': ?held.command?.name},
);

/// The 409 an exposure gets while a manual capture on the host (a Loop, a
/// snapshot, another client's exposure) holds the camera, even between its
/// frames.
HandlerFailure cameraBusy(CameraUse use) => HandlerFailure(
  code: 'rig_busy',
  message: '${use.sentence} Stop it there, or wait for it to end.',
  statusCode: HttpStatus.conflict,
  details: {'activity': RigActivity.manualCapture.name, 'cameraUse': use.name},
);

/// For the reply to a move a run admits (focuser, filter wheel, rotator):
/// who is exposing while it happens, so a client is told that its move lands
/// during someone else's frames. Empty when the camera is free.
Map<String, Object?> cameraInUseField(ProviderContainer container) {
  final use = cameraUseNow(
    container.read,
    askFlats: container.exists(flatWizardProvider),
  );
  if (use == null) return const {};
  return {
    'cameraInUse': {'use': use.name, 'message': use.sentence},
  };
}
