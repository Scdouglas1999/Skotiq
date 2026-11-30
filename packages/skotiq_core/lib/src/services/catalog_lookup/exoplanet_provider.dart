import 'package:http/http.dart' as http;
import '../../models/annotation_data.dart';
import '../../utils/logging_service.dart';
import 'tap_client.dart';

class ExoplanetProvider {
  final TapClient _tap;

  ExoplanetProvider({http.Client? client})
    : _tap = TapClient(
        service: 'NASA Exoplanet Archive',
        endpoint: 'https://exoplanetarchive.ipac.caltech.edu/TAP/sync',
        client: client,
      );

  Future<List<ExoplanetData>> queryByStarName(String starName) async {
    // Sanitize star name for ADQL
    final sanitizedName = starName.replaceAll("'", "''");

    final adql =
        '''
      SELECT pl_name, pl_bmassj, pl_radj, pl_orbper, pl_orbsmax, pl_orbeccen, 
             discoverymethod, disc_year, pl_eqt
      FROM ps
      WHERE hostname = '$sanitizedName' AND default_flag = 1
    ''';

    try {
      // The archive answers format=json as a list of row objects.
      final reply = await _tap.query(adql);
      if (reply is List) {
        return reply
            .map((row) => _parseExoplanet(row as Map<String, dynamic>))
            .toList();
      }
    } catch (e) {
      Log.warning(
        '[EXOPLANET] Error: $e',
        source: 'ExoplanetProvider',
        error: e,
      );
    }

    return [];
  }

  ExoplanetData _parseExoplanet(Map<String, dynamic> row) {
    return ExoplanetData(
      name: row['pl_name']?.toString() ?? 'Unknown',
      mass: _parseDouble(row['pl_bmassj']),
      radius: _parseDouble(row['pl_radj']),
      orbitalPeriod: _parseDouble(row['pl_orbper']),
      semiMajorAxis: _parseDouble(row['pl_orbsmax']),
      eccentricity: _parseDouble(row['pl_orbeccen']),
      discoveryMethod: row['discoverymethod']?.toString(),
      discoveryYear: int.tryParse(row['disc_year']?.toString() ?? ''),
      equilibriumTemp: _parseDouble(row['pl_eqt']),
    );
  }

  double? _parseDouble(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }
}
