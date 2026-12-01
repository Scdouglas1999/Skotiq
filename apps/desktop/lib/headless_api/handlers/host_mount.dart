import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/models.dart' show DeviceType;
import 'package:skotiq_core/providers.dart';

import '../response_helpers.dart';

/// The mount a route that names none commands, or null when there is none.
Future<String?> resolveMount(ProviderContainer container) =>
    rigDeviceId(container.read, DeviceType.mount);

/// The 400 a mount route gives when there is no mount to command.
Response noMountConnected() => jsonBadRequest({'error': 'No mount connected'});
