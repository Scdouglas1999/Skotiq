import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:shelf/shelf.dart';

import '../response_helpers.dart';
import '../validation.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import '../route_table.dart';

/// Why this host's grader rejected a frame, for a linked client's frame
/// inspector and forensics panel.
class ForensicsHandlers implements RouteSource {
  @override
  Map<ApiEndpoint, Function> get routes => {
    ForensicsApi.forCapturedImage: handleForCapturedImage,
    ForensicsApi.forSession: handleForSession,
  };

  final ProviderContainer container;

  ForensicsHandlers(this.container);

  Future<Response> handleForCapturedImage(
    Request request,
    String imageId,
  ) async {
    final id = requirePathInt(imageId, 'imageId', positive: true);
    final record = await container
        .read(frameForensicsReadsProvider)
        .loadForCapturedImage(id);
    return jsonOk({'record': record?.toWireJson()});
  }

  Future<Response> handleForSession(Request request, String sessionId) async {
    final limit =
        optionalQueryInt(
          request.url.queryParameters,
          'limit',
          min: 1,
          max: 500,
        ) ??
        50;
    final records = await container
        .read(frameForensicsReadsProvider)
        .loadRecentForSession(sessionId, limit: limit);
    return jsonOk({
      'records': [for (final record in records) record.toWireJson()],
    });
  }
}
