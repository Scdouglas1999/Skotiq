part of 'annotation_service.dart';

// Click-to-identify query logic

extension ClickIdentifyService on AnnotationService {
  Future<CelestialObjectAnnotation?> identifyAtPixel({
    required PlateSolveData plateSolve,
    required double x,
    required double y,
    double? searchRadiusArcsec,
  }) async {
    final coords = plateSolve.pixelToSky(x, y);

    _logger.debug(
      'Identifying object at $x, $y -> RA: ${coords.ra}, Dec: ${coords.dec}',
      source: 'Annotation',
    );

    final configuredRadius =
        searchRadiusArcsec ??
        (await _ref.read(
          annotationSettingsProvider.future,
        )).clickSearchRadiusArcsec;
    final effectiveRadiusArcsec = configuredRadius.clamp(1.0, 600.0);

    final ObjectLookup lookup;
    try {
      lookup = await getObjectDetails(
        ra: coords.ra,
        dec: coords.dec,
        radiusArcmin: effectiveRadiusArcsec / 60.0,
      ).timeout(const Duration(seconds: 10));
    } on TimeoutException {
      _logger.warning(
        'Click-to-identify timed out after 10s at RA=${coords.ra}, Dec=${coords.dec}',
        source: 'Annotation',
      );
      // Return a sentinel annotation so the UI can distinguish timeout from
      // "nothing found" (null).
      return CelestialObjectAnnotation(
        id: 'timeout_${DateTime.now().millisecondsSinceEpoch}',
        name: 'Query timed out',
        type: ObjectType.unknown,
        ra: coords.ra,
        dec: coords.dec,
        x: x,
        y: y,
        detailedData: ObjectData(
          description:
              'The catalog query timed out after 10 seconds. '
              'Check your network connection and try again.',
          dataSource: 'timeout',
          lastUpdated: DateTime.now(),
        ),
      );
    }

    final details = lookup.details;
    if (details == null) {
      if (lookup.unavailable.isEmpty) return null;
      // Nothing in the installed catalogs, and the online ones could not be
      // asked: that is not "nothing here".
      final services = lookup.unavailable.map((u) => u.service).join(' and ');
      final why = lookup.unavailable.map((u) => u.message).join(' ');
      return CelestialObjectAnnotation(
        id: 'unavailable_${DateTime.now().millisecondsSinceEpoch}',
        name: 'Catalog unavailable',
        type: ObjectType.unknown,
        ra: coords.ra,
        dec: coords.dec,
        x: x,
        y: y,
        detailedData: ObjectData(
          description:
              'Nothing is listed here in the installed catalogs, and $services '
              'could not be asked. $why',
          dataSource: 'unavailable',
          lastUpdated: DateTime.now(),
        ),
      );
    }

    final objectType = _inferObjectType(details.objectClass);
    final name =
        details.catalogIds?['Name'] ??
        (details.catalogIds?['NGC'] != null
            ? 'NGC ${details.catalogIds!['NGC']}'
            : null) ??
        (details.catalogIds?['M'] != null
            ? 'M ${details.catalogIds!['M']}'
            : null) ??
        details.simbadId ??
        'Unknown Object';

    return CelestialObjectAnnotation(
      id: 'identified_${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      type: objectType,
      ra: coords.ra,
      dec: coords.dec,
      x: x,
      y: y,
      catalogId: details.catalogIds?.entries.firstOrNull?.value,
      detailedData: details,
    );
  }

  /// What the installed and online catalogs know at ([ra], [dec]), with the
  /// online catalogs that could not be asked.
  Future<ObjectLookup> getObjectDetails({
    required double ra,
    required double dec,
    double radiusArcmin = 1.0,
  }) async {
    ObjectData? result;
    final unavailable = <CatalogLookupUnavailable>[];

    // 1. Check local DSO catalog first (fast)
    final radiusDeg = radiusArcmin / 60.0;
    try {
      final dsos = await _catalogs.searchDsoNearby(
        ra: ra,
        dec: dec,
        radiusDegrees: radiusDeg,
      );

      if (dsos.isNotEmpty) {
        final closest = dsos.reduce((a, b) {
          final distA = AstronomyCalculations.angularSeparation(
            ra1Deg: ra,
            dec1Deg: dec,
            ra2Deg: a.coordinates.raDegrees,
            dec2Deg: a.coordinates.dec,
          );
          final distB = AstronomyCalculations.angularSeparation(
            ra1Deg: ra,
            dec1Deg: dec,
            ra2Deg: b.coordinates.raDegrees,
            dec2Deg: b.coordinates.dec,
          );
          return distA < distB ? a : b;
        });

        result = ObjectData(
          description: closest.type.displayName,
          objectClass: closest.type.displayName,
          catalogIds: {
            'Name': closest.name,
            if (closest.messierNumber != null)
              'M': closest.messierNumber!.replaceAll('M', ''),
            if (closest.id.startsWith('NGC'))
              'NGC': closest.id.replaceAll('NGC', '').trim(),
            if (closest.id.startsWith('IC'))
              'IC': closest.id.replaceAll('IC', '').trim(),
          },
          lastUpdated: DateTime.now(),
          dataSource: 'Local Catalog',
        );

        _logger.debug(
          'Found in local DSO catalog: ${closest.name}',
          source: 'Annotation',
        );
      }
    } catch (e) {
      _logger.error(
        'Error searching local DSO catalog: $e',
        source: 'Annotation',
      );
    }

    if (result == null) {
      try {
        final stars = await _catalogs.searchStarsNearby(
          ra: ra,
          dec: dec,
          radiusDegrees: radiusDeg,
        );

        if (stars.isNotEmpty) {
          final closest = stars.reduce((a, b) {
            final distA = AstronomyCalculations.angularSeparation(
              ra1Deg: ra,
              dec1Deg: dec,
              ra2Deg: a.coordinates.raDegrees,
              dec2Deg: a.coordinates.dec,
            );
            final distB = AstronomyCalculations.angularSeparation(
              ra1Deg: ra,
              dec1Deg: dec,
              ra2Deg: b.coordinates.raDegrees,
              dec2Deg: b.coordinates.dec,
            );
            return distA < distB ? a : b;
          });

          result = ObjectData(
            description: 'Star',
            objectClass: 'Star',
            spectralType: _parseSpectralType(closest.spectralType),
            distance: closest.distanceParsecs,
            catalogIds: {
              'Name': closest.name,
              if (closest.catalogNumber('HIP') case final hip?) 'HIP': '$hip',
              if (closest.catalogNumber('HD') case final hd?) 'HD': '$hd',
            },
            lastUpdated: DateTime.now(),
            dataSource: 'Local Catalog',
          );

          _logger.debug(
            'Found in local star catalog: ${closest.name}',
            source: 'Annotation',
          );
        }
      } catch (e) {
        _logger.error(
          'Error searching local star catalog: $e',
          source: 'Annotation',
        );
      }
    }

    // 2. Query SIMBAD for identification and basic data
    try {
      final simbadData = await _simbadProvider.queryByCoordinates(
        ra,
        dec,
        radiusArcmin: radiusArcmin,
      );
      if (simbadData != null) {
        result = _mergeObjectData(result, simbadData);
      }
    } on CatalogLookupUnavailable catch (e) {
      _logger.warning('SIMBAD query failed: $e', source: 'Annotation');
      unavailable.add(e);
    } catch (e) {
      _logger.warning('SIMBAD query failed: $e', source: 'Annotation');
    }

    // 3. Query Gaia for stellar properties (if it looks like a star)
    if (result?.objectClass?.toLowerCase().contains('star') == true ||
        result == null) {
      try {
        final gaiaData = await _gaiaProvider.queryByCoordinates(ra, dec);
        if (gaiaData != null) {
          result = _mergeObjectData(result, gaiaData);
        }
      } on CatalogLookupUnavailable catch (e) {
        _logger.warning('Gaia query failed: $e', source: 'Annotation');
        unavailable.add(e);
      } catch (e) {
        _logger.warning('Gaia query failed: $e', source: 'Annotation');
      }
    }

    // 4. Check for Exoplanets (if it's a star)
    if (result != null && result.catalogIds != null) {
      final name =
          result.catalogIds?['Name'] ??
          (result.catalogIds?['HD'] != null
              ? 'HD ${result.catalogIds!['HD']}'
              : null) ??
          result.simbadId;

      if (name != null) {
        try {
          final planets = await _exoplanetProvider.queryByStarName(name);
          if (planets.isNotEmpty) {
            result = result.copyWith(exoplanets: planets);
          }
        } catch (e) {
          _logger.warning('Exoplanet query failed: $e', source: 'Annotation');
        }
      }
    }

    return (details: result, unavailable: unavailable);
  }
}

/// What the catalogs know at a position, and the online catalogs that could
/// not be asked.
typedef ObjectLookup = ({
  ObjectData? details,
  List<CatalogLookupUnavailable> unavailable,
});
