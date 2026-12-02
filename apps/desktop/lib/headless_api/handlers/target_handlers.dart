import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/database.dart' show DbTarget, TargetsCompanion;
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart' show withCatalogObjectTypes;
import 'package:shelf/shelf.dart';

import '../response_helpers.dart';
import '../validation.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import '../route_table.dart';
import 'package:skotiq_core/utils.dart';

class TargetHandlers implements RouteSource {
  @override
  Map<ApiEndpoint, Function> get routes => {
    TargetApi.getAllTargets: handleGetAllTargets,
    TargetApi.getFavoriteTargets: handleGetFavoriteTargets,
    TargetApi.searchTargets: handleSearchTargets,
    TargetApi.getTargetsByType: handleGetTargetsByType,
    TargetApi.getTargetsByPriority: handleGetTargetsByPriority,
    TargetApi.getTargetById: handleGetTargetById,
    TargetApi.createTarget: handleCreateTarget,
    TargetApi.updateTarget: handleUpdateTarget,
    TargetApi.deleteTarget: handleDeleteTarget,
    TargetApi.toggleFavorite: handleToggleFavorite,
    TargetApi.updateProgress: handleUpdateProgress,
  };

  final ProviderContainer container;

  TargetHandlers(this.container);

  LoggingService get _logger => container.read(loggingServiceProvider);

  void _logInfo(String message) =>
      _logger.info(message, source: 'TargetHandlers');

  // A helper rather than `int.parse`: on a malformed path segment `int.parse`
  // throws FormatException, which the generic trap renders as a 500 with a
  // stack trace in the body. BadRequestError becomes a structured 400 through
  // errorTranslationMiddleware.

  Future<Response> handleGetAllTargets(Request request) async {
    final database = container.read(databaseProvider);
    final targets = await database.targetsDao.getAllTargets();

    return jsonOk({'targets': await _targetsToJson(targets)});
  }

  Future<Response> handleGetTargetById(Request request, String id) async {
    final targetId = requirePathInt(id, 'id');
    final database = container.read(databaseProvider);
    final target = await database.targetsDao.getTargetById(targetId);

    if (target == null) {
      return jsonNotFound({'error': 'Target not found: $id'});
    }

    return jsonOk({
      'target': (await _targetsToJson([target])).single,
    });
  }

  Future<Response> handleSearchTargets(Request request) async {
    final query = request.url.queryParameters['query'] ?? '';
    final database = container.read(databaseProvider);
    final targets = await database.targetsDao.searchTargets(query);

    return jsonOk({'targets': await _targetsToJson(targets)});
  }

  Future<Response> handleGetFavoriteTargets(Request request) async {
    final database = container.read(databaseProvider);
    final targets = await database.targetsDao.getFavoriteTargets();

    return jsonOk({'targets': await _targetsToJson(targets)});
  }

  Future<Response> handleCreateTarget(Request request) async {
    _logInfo('[API] POST /api/targets');
    final body = await readBody(request, TargetCreateRequest.fromBody);
    final database = container.read(databaseProvider);

    final companion = TargetsCompanion(
      name: Value(body.name),
      catalogId: Value(body.catalogId),
      ra: Value(body.ra),
      dec: Value(body.dec),
      objectType: Value(body.objectType),
      constellation: Value(body.constellation),
      magnitude: Value(body.magnitude),
      sizeArcmin: Value(body.sizeArcmin),
      positionAngle: Value(body.positionAngle),
      minAltitude: Value(body.minAltitude),
      notes: Value(body.notes),
      isFavorite: Value(body.isFavorite),
      priority: Value(body.priority),
      totalPlannedSubs: Value(body.totalPlannedSubs),
      capturedSubs: Value(body.capturedSubs),
      totalIntegrationSecs: Value(body.totalIntegrationSecs),
      goalIntegrationSecs: Value(body.goalIntegrationSecs),
      filterProgress: Value(body.filterProgress),
    );

    final id = await database.targetsDao.createTarget(companion);

    publishHostMutationFromContainer(
      container,
      entityType: HostMutationEntity.target,
      action: HostMutationAction.created,
      entityId: id.toString(),
      extra: {'name': body.name},
    );
    return jsonOk({'status': 'created', 'id': id});
  }

  Future<Response> handleUpdateTarget(Request request, String id) async {
    _logInfo('[API] PUT /api/targets/$id');
    final targetId = requirePathInt(id, 'id');
    final payload = await readJsonObject(request);
    final database = container.read(databaseProvider);

    final existing = await database.targetsDao.getTargetById(targetId);
    if (existing == null) {
      return jsonNotFound({'error': 'Target not found: $id'});
    }

    // Build updated target. Why optional* with fallback to existing values:
    // PUT semantics here are partial-update — missing fields preserve current
    // state rather than overwriting with null.
    final updated = existing.copyWith(
      name: optionalString(payload, 'name') ?? existing.name,
      catalogId: Value(
        optionalString(payload, 'catalogId') ?? existing.catalogId,
      ),
      ra: optionalDouble(payload, 'ra', min: 0, max: 24) ?? existing.ra,
      dec: optionalDouble(payload, 'dec', min: -90, max: 90) ?? existing.dec,
      objectType: Value(
        optionalString(payload, 'objectType') ?? existing.objectType,
      ),
      constellation: Value(
        optionalString(payload, 'constellation') ?? existing.constellation,
      ),
      magnitude: Value(
        optionalDouble(payload, 'magnitude') ?? existing.magnitude,
      ),
      sizeArcmin: Value(
        optionalDouble(payload, 'sizeArcmin', min: 0) ?? existing.sizeArcmin,
      ),
      positionAngle: Value(
        optionalDouble(payload, 'positionAngle', min: 0, max: 360) ??
            existing.positionAngle,
      ),
      minAltitude:
          optionalDouble(payload, 'minAltitude', min: 0, max: 90) ??
          existing.minAltitude,
      notes: Value(optionalString(payload, 'notes') ?? existing.notes),
      isFavorite: optionalBool(payload, 'isFavorite') ?? existing.isFavorite,
      priority: optionalInt(payload, 'priority', min: 0) ?? existing.priority,
      totalPlannedSubs:
          optionalInt(payload, 'totalPlannedSubs', min: 0) ??
          existing.totalPlannedSubs,
      capturedSubs:
          optionalInt(payload, 'capturedSubs', min: 0) ?? existing.capturedSubs,
      totalIntegrationSecs:
          optionalDouble(payload, 'totalIntegrationSecs', min: 0) ??
          existing.totalIntegrationSecs,
      goalIntegrationSecs:
          optionalDouble(payload, 'goalIntegrationSecs', min: 0) ??
          existing.goalIntegrationSecs,
      filterProgress: Value(
        optionalString(payload, 'filterProgress') ?? existing.filterProgress,
      ),
      updatedAt: DateTime.now(),
    );

    await database.targetsDao.updateTarget(updated);

    publishHostMutationFromContainer(
      container,
      entityType: HostMutationEntity.target,
      action: HostMutationAction.updated,
      entityId: targetId.toString(),
      extra: {'name': updated.name},
    );
    return jsonOk({'status': 'updated'});
  }

  Future<Response> handleDeleteTarget(Request request, String id) async {
    _logInfo('[API] DELETE /api/targets/$id');
    final targetId = requirePathInt(id, 'id');
    final database = container.read(databaseProvider);

    final deleted = await database.targetsDao.deleteTarget(targetId);
    if (deleted == 0) {
      return jsonNotFound({'error': 'Target not found: $id'});
    }

    publishHostMutationFromContainer(
      container,
      entityType: HostMutationEntity.target,
      action: HostMutationAction.deleted,
      entityId: targetId.toString(),
    );
    return jsonOk({'status': 'deleted'});
  }

  Future<Response> handleToggleFavorite(Request request, String id) async {
    _logInfo('[API] POST /api/targets/$id/favorite');
    final targetId = requirePathInt(id, 'id');
    final database = container.read(databaseProvider);

    await database.targetsDao.toggleFavorite(targetId);

    return jsonOk({'status': 'toggled'});
  }

  Future<Response> handleUpdateProgress(Request request, String id) async {
    _logInfo('[API] PUT /api/targets/$id/progress');
    final targetId = requirePathInt(id, 'id');
    final payload = await readJsonObject(request);
    final database = container.read(databaseProvider);

    await database.targetsDao.updateProgress(
      targetId,
      capturedSubs: optionalInt(payload, 'capturedSubs', min: 0),
      totalIntegrationSecs: optionalDouble(
        payload,
        'totalIntegrationSecs',
        min: 0,
      ),
      filterProgress: optionalString(payload, 'filterProgress'),
    );

    return jsonOk({'status': 'updated'});
  }

  Future<Response> handleGetTargetsByType(Request request) async {
    final objectType = request.url.queryParameters['type'] ?? '';
    final database = container.read(databaseProvider);
    final targets = await withCatalogObjectTypes(
      await database.targetsDao.getAllTargets(),
      _logger,
    );

    return jsonOk({
      'targets': [
        for (final t in targets)
          if (t.objectType == objectType) _targetToJson(t),
      ],
    });
  }

  Future<Response> handleGetTargetsByPriority(Request request) async {
    final database = container.read(databaseProvider);
    final targets = await database.targetsDao.getTargetsByPriority();

    return jsonOk({'targets': await _targetsToJson(targets)});
  }

  /// [targets] as JSON, each with the object type it reads
  /// ([withCatalogObjectType]).
  Future<List<Map<String, dynamic>>> _targetsToJson(
    List<DbTarget> targets,
  ) async => [
    for (final t in await withCatalogObjectTypes(targets, _logger))
      _targetToJson(t),
  ];

  Map<String, dynamic> _targetToJson(DbTarget target) {
    return {
      'id': target.id,
      'name': target.name,
      'catalogId': target.catalogId,
      'ra': target.ra,
      'dec': target.dec,
      'objectType': target.objectType,
      'constellation': target.constellation,
      'magnitude': target.magnitude,
      'sizeArcmin': target.sizeArcmin,
      'positionAngle': target.positionAngle,
      'minAltitude': target.minAltitude,
      'notes': target.notes,
      'isFavorite': target.isFavorite,
      'priority': target.priority,
      'totalPlannedSubs': target.totalPlannedSubs,
      'capturedSubs': target.capturedSubs,
      'totalIntegrationSecs': target.totalIntegrationSecs,
      'goalIntegrationSecs': target.goalIntegrationSecs,
      'filterProgress': target.filterProgress,
      'createdAt': target.createdAt.toWireTime(),
      'updatedAt': target.updatedAt.toWireTime(),
    };
  }
}
