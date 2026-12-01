import 'dart:io';

import 'package:skotiq_core/models.dart' show RigActivity;

import '../validation.dart';

/// The 409 a route gives when [held] holds the rig it needs.
HandlerFailure rigBusy(RigActivity held) => HandlerFailure(
  code: 'rig_busy',
  message: '${held.busy}.',
  statusCode: HttpStatus.conflict,
  details: {'activity': held.name},
);
