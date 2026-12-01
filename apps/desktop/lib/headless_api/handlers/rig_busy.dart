import 'dart:io';

import 'package:skotiq_core/models.dart' show RigActivity;
import 'package:skotiq_core/providers.dart' show RigHeld;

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
