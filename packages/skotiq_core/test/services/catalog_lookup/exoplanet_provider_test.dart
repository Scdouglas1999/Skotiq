import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:skotiq_core/src/services/catalog_lookup/exoplanet_provider.dart';

void main() {
  test(
    "a star's lookup asks only for that star's default planet rows",
    () async {
      String? asked;
      final provider = ExoplanetProvider(
        client: MockClient((request) async {
          asked = request.bodyFields['query'];
          return http.Response(
            jsonEncode([
              {'pl_name': 'HD 189733 b', 'disc_year': 2005},
            ]),
            200,
          );
        }),
      );

      final planets = await provider.queryByStarName('HD 189733');

      expect(planets.map((p) => p.name), ['HD 189733 b']);
      expect(
        asked!.replaceAll(RegExp(r'\s+'), ' '),
        contains("WHERE hostname = 'HD 189733' AND default_flag = 1"),
      );
    },
  );
}
