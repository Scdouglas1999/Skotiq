import 'package:drift/drift.dart';

import '../backend/skotiq_backend.dart';
import '../database/daos/targets_dao.dart';
import '../database/database.dart' as db;
import 'catalog_target_resolver.dart';
import 'catalog_target_types.dart';
import '../backend/network_backend.dart';
import '../backend/network_backend/host_data/remote_host_records.dart'
    show targetsFromHostRows;
import '../utils/async_scope.dart';
import '../utils/logging_service.dart';

/// Host-aware targets-library CRUD for planetarium and transient flows.
class TargetLibraryService {
  /// [hostRecords] is the linked host's library, or null where the library
  /// is this process's database. [host] is the backend the service was built
  /// for; work refuses to continue once it is stale. [targetsDao] and [logger]
  /// are asked for at each call, and [onLibraryChanged] runs after each write
  /// so the library's watchers re-read.
  TargetLibraryService({
    required AsyncScope<SkotiqBackend> host,
    HostImagingRecords? hostRecords,
    required TargetsDao Function() targetsDao,
    required LoggingService Function() logger,
    required void Function() onLibraryChanged,
  }) : _host = host,
       _hostRecords = hostRecords,
       _targetsDao = targetsDao,
       _logger = logger,
       _onLibraryChanged = onLibraryChanged;

  final AsyncScope<SkotiqBackend> _host;
  final HostImagingRecords? _hostRecords;
  final TargetsDao Function() _targetsDao;
  final LoggingService Function() _logger;
  final void Function() _onLibraryChanged;

  void _ensureSameHost() =>
      _host.ensureCurrent('the target library was being updated');

  /// Creates a row in the targets library on the imaging host (remote) or
  /// local SQLite (FFI). Returns the new target id.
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
    final host = _hostRecords;
    if (host != null) {
      final id = await host.createTarget({
        'name': name,
        'ra': raHours,
        'dec': decDegrees,
        if (catalogId != null) 'catalogId': catalogId,
        if (objectType != null) 'objectType': objectType,
        if (constellation != null) 'constellation': constellation,
        if (magnitude != null) 'magnitude': magnitude,
        if (sizeArcmin != null) 'sizeArcmin': sizeArcmin,
        if (positionAngle != null) 'positionAngle': positionAngle,
        'minAltitude': minAltitude,
        if (notes != null) 'notes': notes,
        'isFavorite': isFavorite,
        'priority': priority,
      });
      _ensureSameHost();
      _invalidateCatalog();
      return id;
    }

    final targetsDao = _targetsDao();
    final id = await targetsDao.createTarget(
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
    _invalidateCatalog();
    return id;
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
    _ensureSameHost();
    final candidates = await _loadTargets();
    _ensureSameHost();
    final existing = resolveDbTargetForCatalog(
      candidates: candidates,
      targetName: targetName,
      catalogId: catalogId,
      raHours: raHours,
      decDegrees: decDegrees,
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

  /// Saved targets matching [query]: the linked host searches its own
  /// library, this machine its database. Each reads with the object type
  /// the catalog gives it ([withCatalogObjectType]).
  Future<List<db.DbTarget>> searchTargets(String query) async {
    _ensureSameHost();
    final host = _hostRecords;
    final List<db.DbTarget> rows;
    if (host != null) {
      rows = targetsFromHostRows(await host.searchTargets(query));
    } else {
      rows = await _targetsDao().searchTargets(query);
    }
    final typed = await withCatalogObjectTypes(rows, _logger());
    _ensureSameHost();
    return typed;
  }

  Future<List<db.DbTarget>> _loadTargets() async {
    final host = _hostRecords;
    if (host != null) {
      return List<db.DbTarget>.unmodifiable(
        targetsFromHostRows(await host.getAllTargets()),
      );
    }
    final dao = _targetsDao();
    return dao.getAllTargets();
  }

  void _invalidateCatalog() => _onLibraryChanged();
}
