// Every route that needs the host's observing site refuses the same way when
// none is set.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/handlers/scheduler_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/suggestion_handlers.dart';

void main() {
  late SkotiqDatabase database;
  late ProviderContainer container;

  setUp(() {
    database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
  });

  tearDown(() async {
    container.dispose();
    await database.close();
  });

  Request get(String path) =>
      Request('GET', Uri.parse('http://localhost/api/$path'));

  Future<String?> refusal(Future<Response> response) async {
    final r = await response;
    expect(r.statusCode, HttpStatus.badRequest);
    return (jsonDecode(await r.readAsString()) as Map)['error'] as String?;
  }

  test(
    'scheduler and suggestion routes give one refusal with no site',
    () async {
      final scheduler = SchedulerHandlers(container);
      final suggestions = SuggestionHandlers(container);

      final twilight = await refusal(
        scheduler.handleGetTwilightTimes(get('scheduler/twilight')),
      );
      final tonight = await refusal(
        suggestions.handleGetSuggestionsForTonight(get('suggestions/tonight')),
      );

      expect(
        twilight,
        'No observer location configured. Set location in settings first.',
      );
      expect(tonight, twilight);
    },
  );
}
