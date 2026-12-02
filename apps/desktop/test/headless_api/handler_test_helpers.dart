import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart' show SequenceWireIssue;
import 'package:skotiq_desktop/headless_api/sequence_wire_validation.dart';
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

/// Stands in for the native wire check of `POST /api/sequencer/load`: every
/// document gets [findings].
Override wireCheckAnswering(List<SequenceWireIssue> Function() findings) =>
    sequenceWireCheckProvider.overrideWithValue((_) => findings());

/// [response] as the host's error translation answers it.
Future<Response> translateHandlerErrors(Future<Response> response) async =>
    errorTranslationMiddleware(
      logError: (_, {fields}) {},
      requestIdFor: (_) => 'test-request',
    )((_) => response)(Request('GET', Uri.parse('http://localhost/')));

/// The answer to a refused request body: its status and JSON body, minus
/// the request id the translation adds.
Future<Map<String, Object?>> refusalOf(Future<Response> response) async {
  final translated = await translateHandlerErrors(response);
  final body = Map<String, dynamic>.from(
    jsonDecode(await translated.readAsString()) as Map,
  )..remove('requestId');
  return {'status': translated.statusCode, 'body': body};
}

/// A 400 answered with [body].
Map<String, Object?> badRequest(Map<String, Object?> body) => {
  'status': 400,
  'body': body,
};

/// The 400 a [BadRequestError] for [field] answers with.
Map<String, Object?> badField(
  String field,
  String expected, {
  String? message,
  String? error,
}) => badRequest({
  'error': error ?? message ?? '$field is required',
  'code': 'invalid_request',
  'field': field,
  'expected': expected,
  'message': ?message,
});
