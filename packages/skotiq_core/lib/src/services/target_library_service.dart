import 'package:drift/drift.dart';

import '../backend/skotiq_backend.dart';
import '../database/database.dart' as db;
import '../database/stores/host_records.dart';
import 'catalog_target_resolver.dart';
import 'catalog_target_types.dart';
import '../utils/async_scope.dart';
import '../utils/logging_service.dart';

/// Adding to and searching the target library of the imaging host, for the
/// planetarium and transient flows.
class TargetLibraryService {
  /// [library] is the imaging host's target library. [host] is the backend
  /// the service was built for; work refuses to continue once it is stale.
  /// [logger] is asked for at each call, and [onLibraryChanged] runs after
  /// each write so the library's watchers re-read.
  TargetLibraryService({
    required AsyncScope<SkotiqBackend> host,
    required TargetLibrary library,
    required LoggingService Function() logger,
    required void Function() onLibraryChanged,
  }) : _host = host,
       _library = library,
       _logger = logger,
       _onLibraryChanged = onLibraryChanged;

  final AsyncScope<SkotiqBackend> _host;
  final TargetLibrary _library;
  final LoggingService Function() _logger;
  final void Function() _onLibraryChanged;

  void _ensureSameHost() =>
      _host.ensureCurrent('the target library was being updated');

  /// Adds a target to the library and returns its id.
  Future<int> createTarget({
    required String name,
    required double raHours,
    required double decDegrees,
    String? catalogId,
    String? objectType,
    String? constellation,
    double? magnitude,
    double? sizeArcmin,
    double? positionAngle,
    double minAltitude = 30.0,
    String? notes,
    bool isFavorite = false,
    int priority = 5,
  }) async {
    _ensureSameHost();
    final id = await _library.createTarget(
      db.TargetsCompanion.insert(
        name: name,
        catalogId: Value(catalogId),
        ra: raHours,
        dec: decDegrees,
        objectType: Value(objectType),
        constellation: Value(constellation),
        magnitude: Value(magnitude),
        sizeArcmin: Value(sizeArcmin),
        positionAngle: Value(positionAngle),
        minAltitude: Value(minAltitude),
        notes: Value(notes),
        isFavorite: Value(isFavorite),
        priority: Value(priority),
      ),
    );
    _ensureSameHost();
    _onLibraryChanged();
    return id;
  }

  /// The library target a catalog object is ([resolveDbTargetForCatalog]),
  /// or null when the library has none.
  Future<db.DbTarget?> findCatalogTarget({
    required String targetName,
    required double raHours,
    required double decDegrees,
    String? catalogId,
  }) async {
    _ensureSameHost();
    final candidates = await _loadTargets();
    _ensureSameHost();
    return resolveDbTargetForCatalog(
      candidates: candidates,
      targetName: targetName,
      catalogId: catalogId,
      raHours: raHours,
      decDegrees: decDegrees,
    );
  }

  /// Resolves an existing library target or creates one on the host/local DB.
  Future<db.DbTarget> ensureCatalogTarget({
    required String targetName,
    required double raHours,
    required double decDegrees,
    String? catalogId,
    String? objectType,
    String? constellation,
    double? magnitude,
    double? sizeArcmin,
  }) async {
    final existing = await findCatalogTarget(
      targetName: targetName,
      raHours: raHours,
      decDegrees: decDegrees,
      catalogId: catalogId,
    );
    if (existing != null) {
      return existing;
    }

    final id = await createTarget(
      name: targetName,
      raHours: raHours,
      decDegrees: decDegrees,
      catalogId: catalogId ?? targetName,
      objectType: objectType,
      constellation: constellation,
      magnitude: magnitude,
      sizeArcmin: sizeArcmin,
    );
    _ensureSameHost();

    final refreshed = await _loadTargets();
    _ensureSameHost();
    for (final target in refreshed) {
      if (target.id == id) {
        return target;
      }
    }

    return db.DbTarget(
      id: id,
      name: targetName,
      catalogId: catalogId ?? targetName,
      objectType: objectType,
      ra: raHours,
      dec: decDegrees,
      constellation: constellation,
      magnitude: magnitude,
      sizeArcmin: sizeArcmin,
      minAltitude: 30.0,
      priority: 5,
      totalPlannedSubs: 0,
      capturedSubs: 0,
      totalIntegrationSecs: 0,
      goalIntegrationSecs: 0,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      isFavorite: false,
    );
  }

  /// Saved targets matching [query], each with the object type the catalog
  /// gives it ([withCatalogObjectType]).
  Future<List<db.DbTarget>> searchTargets(String query) async {
    _ensureSameHost();
    final rows = await _library.searchTargets(query);
    final typed = await withCatalogObjectTypes(rows, _logger());
    _ensureSameHost();
    return typed;
  }

  Future<List<db.DbTarget>> _loadTargets() => _library.getAllTargets();
}
