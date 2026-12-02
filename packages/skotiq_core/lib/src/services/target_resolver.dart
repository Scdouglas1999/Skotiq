import 'package:skotiq_astro/skotiq_astro.dart';

import '../database/database.dart' as db;
import 'sesame_name_resolver.dart';

/// Where a [TargetMatch] came from.
enum TargetMatchSource {
  /// The loaded deep-sky catalog, ranked by [TargetNameResolver].
  catalog,

  /// The saved target library.
  library,

  /// The installed catalogs' text search ([CatalogManager.search]), which
  /// also reaches faint objects and named stars.
  catalogSearch,

  /// SIMBAD, by exact name.
  simbad,
}

/// One object a target name resolved to.
class TargetMatch {
  final String name;
  final String? catalogId;

  /// J2000.
  final double raHours;
  final double decDegrees;
  final double? magnitude;
  final String? objectType;
  final TargetMatchSource source;

  /// The query names this object outright (a designation or a name), rather
  /// than only appearing inside one of its identifiers.
  final bool exact;

  /// `targets.id` when the match is a library row.
  final int? libraryTargetId;

  /// The catalog object, for a [TargetMatchSource.catalog] match.
  final DeepSkyObject? object;

  const TargetMatch({
    required this.name,
    required this.raHours,
    required this.decDegrees,
    required this.source,
    required this.exact,
    this.catalogId,
    this.magnitude,
    this.objectType,
    this.libraryTargetId,
    this.object,
  });

  factory TargetMatch.fromRanked(RankedTarget ranked) {
    final object = ranked.object;
    return TargetMatch(
      name: object.name,
      catalogId: object.id,
      raHours: object.coordinates.ra,
      decDegrees: object.coordinates.dec,
      magnitude: object.magnitude,
      objectType: object.type.displayName,
      source: TargetMatchSource.catalog,
      exact: ranked.quality.isExact,
      object: object,
    );
  }

  /// [row] as a match for [query]: exact when its name or catalog id is the
  /// query by the target-name rule.
  factory TargetMatch.fromLibrary(db.DbTarget row, String query) => TargetMatch(
    name: row.name,
    catalogId: row.catalogId,
    raHours: row.ra,
    decDegrees: row.dec,
    magnitude: row.magnitude,
    objectType: row.objectType,
    source: TargetMatchSource.library,
    exact: _names(query, row.name) || _names(query, row.catalogId),
    libraryTargetId: row.id,
  );

  /// [result] as a match for [query], by the same rule as a library row.
  factory TargetMatch.fromCatalogSearch(
    CatalogSearchResult result,
    String query,
  ) => TargetMatch(
    name: result.name,
    catalogId: result.catalogId,
    raHours: result.ra / 15.0,
    decDegrees: result.dec,
    magnitude: result.magnitude,
    objectType: result.type,
    source: TargetMatchSource.catalogSearch,
    exact: _names(query, result.name) || _names(query, result.catalogId),
  );

  factory TargetMatch.fromSimbad(ResolvedTargetName resolved) => TargetMatch(
    name: resolved.mainId,
    catalogId: resolved.mainId,
    raHours: resolved.raHours,
    decDegrees: resolved.decDegrees,
    objectType: resolved.objectType,
    source: TargetMatchSource.simbad,
    exact: true,
  );

  /// The target-name rule, read without spaces: a star id is filed as
  /// `HIP91262` and typed as `HIP 91262`.
  static bool _names(String query, String? name) =>
      name != null && _spaceless(name) == _spaceless(query);

  static String _spaceless(String name) =>
      normalizeTargetName(name).replaceAll(' ', '');
}

/// The matches of one source, or why that source could not be read.
class TargetSourceResult {
  final List<TargetMatch> matches;
  final Object? error;
  final StackTrace? stackTrace;

  const TargetSourceResult(this.matches) : error = null, stackTrace = null;
  const TargetSourceResult.failed(Object this.error, this.stackTrace)
    : matches = const [];
}

/// The one name-to-coordinates resolver every target search reads: the
/// loaded deep-sky catalog ranked by [TargetNameResolver], the saved target
/// library, the installed catalogs' text search, and SIMBAD by exact name.
///
/// Each source is read on its own, so a surface states which ones failed and
/// still shows what the others found.
class TargetResolver {
  TargetResolver({
    required Future<List<DeepSkyObject>> Function() loadDsos,
    required Future<List<db.DbTarget>> Function(String query) searchLibrary,
    required Future<List<CatalogSearchResult>> Function(String query)
    searchCatalogs,
    required SesameNameResolver Function() online,
  }) : _loadDsos = loadDsos,
       _searchLibrary = searchLibrary,
       _searchCatalogs = searchCatalogs,
       _online = online;

  final Future<List<DeepSkyObject>> Function() _loadDsos;
  final Future<List<db.DbTarget>> Function(String query) _searchLibrary;
  final Future<List<CatalogSearchResult>> Function(String query)
  _searchCatalogs;
  final SesameNameResolver Function() _online;

  /// The loaded catalog ranked against [query], best first.
  Future<TargetSourceResult> ranked(String query, {int limit = 50}) =>
      _read(() async {
        final dsos = await _loadDsos();
        return [
          for (final r in TargetNameResolver.rank(query, dsos, limit: limit))
            TargetMatch.fromRanked(r),
        ];
      });

  /// Library rows whose name or catalog id contains [query].
  Future<TargetSourceResult> library(String query) => _read(() async {
    final rows = await _searchLibrary(query);
    return [for (final row in rows) TargetMatch.fromLibrary(row, query)];
  });

  /// The installed catalogs' text search, at most [limit] results.
  Future<TargetSourceResult> catalogSearch(String query, {int limit = 12}) =>
      _read(() async {
        final results = await _searchCatalogs(query);
        return [
          for (final result in results.take(limit))
            TargetMatch.fromCatalogSearch(result, query),
        ];
      });

  /// SIMBAD's object named exactly [query], or null when it has none.
  /// Throws [TargetNameLookupUnavailable] when SIMBAD cannot be asked.
  Future<TargetMatch?> online(String query) async {
    final resolved = await _online().resolve(query);
    return resolved == null ? null : TargetMatch.fromSimbad(resolved);
  }

  static Future<TargetSourceResult> _read(
    Future<List<TargetMatch>> Function() read,
  ) async {
    try {
      return TargetSourceResult(await read());
    } catch (error, stackTrace) {
      return TargetSourceResult.failed(error, stackTrace);
    }
  }
}
