// A plan loaded through POST /api/sequencer/load points at this rig's
// co-imaging tile, as a plan the app starts does, and a plan already framed
// for the tile is not moved a second time.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_desktop/headless_api/handlers/sequencer_handlers.dart';

import 'handler_test_helpers.dart';

class _MockSequencerBackend extends Mock implements SequencerBackend {}

const _hubKey = 'https://hub.example.org';
const _centerRaDeg = 148.9;
const _centerDecDeg = 60.0;

void main() {
  late _MockSequencerBackend sequencer;
  late SequencerHandlers handlers;
  late CoImagingSessionsDao sessions;

  setUp(() async {
    sequencer = _MockSequencerBackend();
    when(() => sequencer.sequencerLoadJson(any())).thenAnswer((_) async {});
    final container = createHeadlessTestContainer(
      overrides: [
        sequencerBackendProvider.overrideWithValue(sequencer),
        wireCheckAnswering(() => const []),
        coImagingSessionServiceProvider.overrideWith(
          (ref) => CoImagingSessionService(
            credentialsResolver: () async => ConstellationCredentials(
              hubBaseUrl: Uri.parse(_hubKey),
              bearerToken: 'tok',
            ),
            sessionsDao: ref.watch(coImagingSessionsDaoProvider),
            logger: LoggingService(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    sessions = container.read(coImagingSessionsDaoProvider);
    await sessions.upsertMembership(
      _hubKey,
      's1',
      targetRaDeg: _centerRaDeg,
      targetDecDeg: _centerDecDeg,
      framingOffsetIndex: 3,
      framingOffsetRaArcsec: 90.0,
      framingOffsetDecArcsec: 36.0,
      active: true,
    );
    handlers = SequencerHandlers(container);
  });

  String plan({required double raHours, required double decDeg}) => jsonEncode({
    'id': 'plan',
    'name': 'Shared field',
    'nodes': [
      {
        'id': 't1',
        'name': 'M81',
        'node_type': {
          'type': 'TargetHeader',
          'target_name': 'M81',
          'ra_hours': raHours,
          'dec_degrees': decDeg,
          'mosaic_panel': null,
        },
        'enabled': true,
        'children': <String>[],
      },
    ],
    'root_node_id': 't1',
    'metadata': <String, String>{},
  });

  Future<Map<String, dynamic>> loadAndReadTarget(String json) async {
    final response = await translateHandlerErrors(
      handlers.handleSequencerLoad(
        Request(
          'POST',
          Uri.parse('http://localhost/api/sequencer/load'),
          body: jsonEncode({'json': json}),
        ),
      ),
    );
    expect(response.statusCode, 200);
    final sent =
        verify(() => sequencer.sequencerLoadJson(captureAny())).captured.single
            as String;
    final node = ((jsonDecode(sent) as Map)['nodes'] as List).single as Map;
    return Map<String, dynamic>.from(node['node_type'] as Map);
  }

  test('a co-imaged target is sent at this rig\'s tile', () async {
    final target = await loadAndReadTarget(
      plan(raHours: _centerRaDeg / 15.0, decDeg: _centerDecDeg),
    );
    expect(
      (target['ra_hours'] as num) * 15.0,
      closeTo(_centerRaDeg + 0.05, 1e-9),
    );
    expect(target['dec_degrees'], closeTo(_centerDecDeg + 0.01, 1e-9));
  });

  test('a plan already framed for the tile is not offset twice', () async {
    final tileRaHours = (_centerRaDeg + 0.05) / 15.0;
    const tileDec = _centerDecDeg + 0.01;
    final target = await loadAndReadTarget(
      plan(raHours: tileRaHours, decDeg: tileDec),
    );
    expect(target['ra_hours'], closeTo(tileRaHours, 1e-12));
    expect(target['dec_degrees'], closeTo(tileDec, 1e-12));
  });

  test('an ordinary target is sent as it is', () async {
    final target = await loadAndReadTarget(plan(raHours: 5.5, decDeg: -5.4));
    expect(target['ra_hours'], 5.5);
    expect(target['dec_degrees'], -5.4);
  });
}
