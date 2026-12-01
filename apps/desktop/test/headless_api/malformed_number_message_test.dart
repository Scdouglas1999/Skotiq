import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_desktop/headless_api/handlers/science_handlers.dart';
import 'package:skotiq_desktop/headless_api/validation.dart';

import 'handler_test_helpers.dart';

Map<String, Object?> _bodyOf(void Function() read) {
  try {
    read();
  } on BadRequestError catch (e) {
    return e.toJsonBody();
  }
  fail('no BadRequestError');
}

void main() {
  group('a malformed number in a path or query says what it got', () {
    test('a path id that is not a number', () {
      final body = _bodyOf(() {
        requirePathInt('abc', 'sessionId');
      });
      expect(body['message'], 'sessionId must be an integer, got "abc"');
      expect(body['expected'], 'integer');
    });

    test('a positive path id that is zero', () {
      final body = _bodyOf(() {
        requirePathInt('0', 'runId', positive: true);
      });
      expect(body['message'], 'runId must be a positive integer, got "0"');
      expect(body['expected'], 'positive integer');
    });

    test('a query number that does not parse is not reported missing', () {
      final asInt = _bodyOf(() {
        requireQueryInt({'limit': 'many'}, 'limit');
      });
      expect(asInt['message'], 'limit must be an integer, got "many"');
      final asDouble = _bodyOf(() {
        optionalQueryDouble({'temperatureC': 'cold'}, 'temperatureC');
      });
      expect(asDouble['message'], 'temperatureC must be a number, got "cold"');
    });

    test('a route reads its path id through the same rule', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final response = await translateHandlerErrors(
        ScienceHandlers(container).handleGetSessionBundle(
          Request(
            'GET',
            Uri.parse('http://localhost/api/science/session/abc/bundle'),
          ),
          'abc',
        ),
      );
      expect(response.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['message'], 'sessionId must be an integer, got "abc"');
    });
  });
}
