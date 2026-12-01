import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_desktop/headless_api_server/http_middleware.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:shelf/shelf.dart';

ProviderContainer createHeadlessTestContainer({
  List<Override> overrides = const [],
}) {
  final database = SkotiqDatabase.forTesting(NativeDatabase.memory());
  addTearDown(database.close);
  return ProviderContainer(
    overrides: [databaseProvider.overrideWithValue(database), ...overrides],
  );
}

/// [response] as the host's error translation answers it.
Future<Response> translateHandlerErrors(Future<Response> response) async =>
    errorTranslationMiddleware(
      logError: (_, {fields}) {},
      requestIdFor: (_) => 'test-request',
    )((_) => response)(Request('GET', Uri.parse('http://localhost/')));
