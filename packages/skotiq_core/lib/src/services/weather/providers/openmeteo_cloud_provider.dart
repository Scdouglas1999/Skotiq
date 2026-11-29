import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:skotiq_remote_protocol/codec.dart';
import '../../../models/weather/weather_models.dart';
import '../radar_provider.dart';
import '../transient_http_retry.dart';

/// Open-Meteo API provider for cloud cover percentage data.
///
/// Unlike traditional radar providers, this provides numerical cloud cover
/// percentage data rather than radar imagery. It supplements radar providers
/// with cloud density values used for threshold calculations.
///
/// Uses the free Open-Meteo API (no API key required) to fetch hourly
/// cloud cover percentages with both historical and forecast data.
class OpenMeteoCloudProvider extends RadarProvider {
  final http.Client _httpClient;

  static const String _baseUrl = 'https://api.open-meteo.com/v1/forecast';

  /// Number of past days to fetch (0-92).
  static const int _pastDays = 1;

  /// Number of forecast days to fetch (1-16).
  ///
  /// Multi-night planning (This Week forecast) needs the full week; Open-Meteo
  /// allows up to 16. Near-term radar/cloud consumers are unaffected — they
  /// read only the leading frames.
  static const int _forecastDays = 7;

  /// Creates an Open-Meteo cloud cover provider.
  ///
  /// Optionally accepts a custom [httpClient] for testing.
  OpenMeteoCloudProvider({http.Client? httpClient})
    : _httpClient = httpClient ?? http.Client();

  @override
  String get name => 'Open-Meteo Cloud Cover';

  @override
  RadarProviderType get providerType => RadarProviderType.openmeteo;

  @override
  GeoBounds get coverageBounds => const GeoBounds.global();

  @override
  Future<RadarFetchResult> fetchRadarFrames({
    required double latitude,
    required double longitude,
    double radiusKm = 100.0,
  }) async => cloudCoverFrames(
    await fetchCloudCover(latitude: latitude, longitude: longitude),
    latitude: latitude,
    longitude: longitude,
  );

  /// The site's hourly cloud cover, a day back and the forecast days ahead.
  Future<CloudCoverSeries> fetchCloudCover({
    required double latitude,
    required double longitude,
  }) async {
    try {
      // `timezone=UTC` is REQUIRED, not cosmetic: without it Open-Meteo returns
      // hourly timestamps in the location's local time as naive ISO-8601
      // strings (e.g. "2026-05-30T18:00", no zone designator). `DateTime.parse`
      // would then interpret those as device-local instants, shifting every
      // frame by the device's UTC offset. The multi-night forecast matches
      // frames against UTC dark-hour samples within a tight 90-minute
      // tolerance, so a multi-hour shift would push nearly every dark hour out
      // of tolerance and silently collapse the whole week to "unavailable" for
      // any non-UTC user. Pinning the API to UTC and parsing the (now genuinely
      // UTC) naive strings as UTC keeps each sample's time a true UTC instant.
      final uri = Uri.parse(_baseUrl).replace(
        queryParameters: {
          'latitude': latitude.toString(),
          'longitude': longitude.toString(),
          'hourly': 'cloud_cover',
          'forecast_days': _forecastDays.toString(),
          'past_days': _pastDays.toString(),
          'timezone': 'UTC',
        },
      );

      // Fetch data from API, retrying transient 5xx / dropped-TLS blips —
      // Open-Meteo's single host degrades that way under load.
      final response = await getWithTransientRetry(_httpClient, uri);

      if (response.statusCode != 200) {
        return CloudCoverSeries.error(
          'Open-Meteo API returned status ${response.statusCode}',
        );
      }

      final Map<String, dynamic> json;
      try {
        json = jsonDecode(response.body) as Map<String, dynamic>;
      } catch (e) {
        return CloudCoverSeries.error('Failed to parse JSON response: $e');
      }

      final hourly = json['hourly'] as Map<String, dynamic>?;
      if (hourly == null) {
        return CloudCoverSeries.error('Missing hourly data in response');
      }

      final timeList = hourly['time'] as List<dynamic>?;
      final cloudCoverList = hourly['cloud_cover'] as List<dynamic>?;

      if (timeList == null || cloudCoverList == null) {
        return CloudCoverSeries.error(
          'Missing time or cloud_cover data in response',
        );
      }

      if (timeList.length != cloudCoverList.length) {
        return CloudCoverSeries.error(
          'Time and cloud_cover arrays have different lengths',
        );
      }

      // Timestamps are UTC (we requested `timezone=UTC`), so compare against
      // a UTC "now" for the forecast flag.
      final now = DateTime.now().toUtc();
      final samples = <CloudCoverSample>[];

      for (int i = 0; i < timeList.length; i++) {
        final timeStr = timeList[i] as String?;
        final cloudCoverValue = cloudCoverList[i];

        if (timeStr == null) {
          continue; // Skip null entries
        }

        // Asked with `timezone=UTC`, Open-Meteo sends UTC times with no
        // offset ("2026-05-30T18:00").
        final timestamp = tryParseInstant(timeStr, offsetless: Offsetless.utc);
        if (timestamp == null) continue;

        // Parse cloud cover value (can be null for missing data)
        final double cloudCover;
        if (cloudCoverValue == null) {
          continue; // Skip missing data points
        } else if (cloudCoverValue is num) {
          cloudCover = cloudCoverValue.toDouble();
        } else {
          continue; // Skip invalid types
        }

        final clampedCloudCover = cloudCover.clamp(0.0, 100.0);

        samples.add(
          CloudCoverSample(
            time: timestamp,
            fraction: clampedCloudCover / 100.0,
            isForecast: timestamp.isAfter(now),
          ),
        );
      }

      if (samples.isEmpty) {
        return CloudCoverSeries.error('No valid cloud cover data available');
      }

      return CloudCoverSeries.success(samples);
    } on http.ClientException catch (e) {
      return CloudCoverSeries.error('Network error: $e');
    } catch (e) {
      return CloudCoverSeries.error('Unexpected error: $e');
    }
  }

  @override
  (Duration history, Duration forecast) getAvailableTimeRange() {
    // Open-Meteo provides 1 day of history and 2 days of forecast
    return (const Duration(hours: 24), const Duration(hours: 48));
  }

  @override
  String buildTileUrl(RadarFrame frame, int z, int x, int y) {
    // No map tiles: the frames are uniform boxes (see [cloudCoverFrames]).
    return '';
  }

  @override
  void dispose() {
    _httpClient.close();
    super.dispose();
  }
}
