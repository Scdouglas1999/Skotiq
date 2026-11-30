import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:http/http.dart' as http;

import '../../errors/error_text.dart';

/// An online catalog could not be asked: no network, a timeout, a server
/// error or an answer that is not a TAP reply. Distinct from "the catalog has
/// nothing here", which is an empty answer.
class CatalogLookupUnavailable implements Exception {
  /// The catalog service, as an operator knows it ("SIMBAD", "Gaia DR3").
  final String service;

  /// Why, as a sentence an operator reads.
  final String message;

  const CatalogLookupUnavailable(this.service, this.message);

  @override
  String toString() => message;
}

/// A synchronous ADQL query against one IVOA TAP service, answered as JSON.
class TapClient {
  /// The catalog service, as an operator knows it.
  final String service;
  final Uri endpoint;

  /// How long a query may take; null leaves it to the caller.
  final Duration? timeout;
  final http.Client? _client;

  TapClient({
    required this.service,
    required String endpoint,
    this.timeout,
    http.Client? client,
  }) : endpoint = Uri.parse(endpoint),
       _client = client;

  /// The decoded JSON reply to [adql].
  ///
  /// Throws [CatalogLookupUnavailable] when the service could not be asked or
  /// did not answer with JSON.
  Future<Object?> query(String adql) async {
    final client = _client ?? http.Client();
    try {
      final request = client.post(
        endpoint,
        body: {
          'request': 'doQuery',
          'lang': 'adql',
          'format': 'json',
          'query': adql,
        },
      );
      final limit = timeout;
      final response = limit == null
          ? await request
          : await request.timeout(limit);
      if (response.statusCode != 200) {
        throw CatalogLookupUnavailable(
          service,
          '$service answered HTTP ${response.statusCode}.',
        );
      }
      try {
        return jsonDecode(response.body);
      } on FormatException {
        throw CatalogLookupUnavailable(
          service,
          '$service answered something that is not a catalog reply.',
        );
      }
    } on CatalogLookupUnavailable {
      rethrow;
    } on TimeoutException {
      throw CatalogLookupUnavailable(
        service,
        '$service did not answer within ${timeout?.inSeconds} s.',
      );
    } on SocketException catch (error) {
      final why = error.osError?.message;
      throw CatalogLookupUnavailable(
        service,
        'Could not reach $service'
        '${why == null || why.isEmpty ? '' : ' ($why)'}.',
      );
    } on Exception catch (error) {
      throw CatalogLookupUnavailable(
        service,
        'Could not reach $service: ${userFacingError(error)}.',
      );
    } finally {
      if (_client == null) client.close();
    }
  }

  /// The rows of a TAP JSON reply whose `data` is a list of row lists (the
  /// VOTable-in-JSON shape SIMBAD and Gaia send); empty when it has none.
  static List<List<Object?>> rows(Object? reply) {
    final data = reply is Map ? reply['data'] : null;
    if (data is! List) return const [];
    return [
      for (final row in data)
        if (row is List) row.cast<Object?>(),
    ];
  }
}
