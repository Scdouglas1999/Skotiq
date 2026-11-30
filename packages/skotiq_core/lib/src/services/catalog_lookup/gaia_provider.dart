import 'package:http/http.dart' as http;
import '../../models/annotation_data.dart';
import '../../utils/logging_service.dart';
import 'tap_client.dart';

class GaiaProvider {
  final TapClient _tap;

  GaiaProvider({http.Client? client})
    : _tap = TapClient(
        service: 'Gaia DR3',
        endpoint: 'https://gea.esac.esa.int/tap-server/tap/sync',
        client: client,
      );

  /// The Gaia DR3 source nearest ([ra], [dec]) within [radiusArcsec], or
  /// null when Gaia has none there.
  ///
  /// Throws [CatalogLookupUnavailable] when Gaia could not be asked.
  Future<ObjectData?> queryByCoordinates(
    double ra,
    double dec, {
    double radiusArcsec = 5.0,
  }) async {
    final adql =
        '''
      SELECT TOP 1
      source_id, ra, dec, parallax, pmra, pmdec, 
      phot_g_mean_mag, teff_gspphot, mass_flame, radius_flame, dist_gspphot
      FROM gaiadr3.gaia_source
      WHERE 1=CONTAINS(POINT('ICRS', ra, dec), CIRCLE('ICRS', $ra, $dec, ${radiusArcsec / 3600.0}))
    ''';

    try {
      final rows = TapClient.rows(await _tap.query(adql));
      if (rows.isNotEmpty) {
        final row = rows.first;
        return ObjectData(
          description: 'Gaia DR3 Source',
          parallax: _parseDouble(row[3]),
          distance: _parseDouble(row[10]), // dist_gspphot
          temperature: _parseDouble(row[7]), // teff
          mass: _parseDouble(row[8]), // mass
          radius: _parseDouble(row[9]), // radius
          dataSource: 'Gaia DR3',
          lastUpdated: DateTime.now(),
        );
      }
    } on CatalogLookupUnavailable {
      rethrow;
    } catch (e) {
      Log.warning('[GAIA] Error: $e', source: 'GaiaProvider', error: e);
    }

    return null;
  }

  double? _parseDouble(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }
}
