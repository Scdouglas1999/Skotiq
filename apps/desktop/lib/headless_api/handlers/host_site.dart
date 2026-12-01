import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/models.dart' show ObserverLocation;
import 'package:skotiq_core/providers.dart';

import '../response_helpers.dart';

/// The host's observing site from its settings, or null when none is set.
Future<ObserverLocation?> hostSite(ProviderContainer container) async =>
    (await container.read(appSettingsProvider.future)).observerSite;

/// The 400 a route that cannot answer without an observing site gives.
Response noHostSite([
  String message =
      'No observer location configured. Set location in settings first.',
]) => jsonBadRequest({'error': message});
