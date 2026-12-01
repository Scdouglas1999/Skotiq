import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/handlers/sequencer_handlers.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import 'package:shelf/shelf.dart';

class _MockSequencerBackend extends Mock implements SequencerBackend {}

void main() {
  test(
    'the active run route hands the backend the imaging session too',
    () async {
      final backend = _MockSequencerBackend();
      when(
        () => backend.sequencerSetActiveSequenceRunId(
          any(),
          imagingSessionId: any(named: 'imagingSessionId'),
        ),
      ).thenAnswer((_) async {});
      final container = ProviderContainer(
        overrides: [sequencerBackendProvider.overrideWithValue(backend)],
      );
      addTearDown(container.dispose);

      final response = await SequencerHandlers(container)
          .handleSequencerSetActiveSequenceRunId(
            Request(
              'POST',
              Uri.parse(
                'http://localhost/api/sequencer/active-sequence-run-id',
              ),
              body: jsonEncode(
                const ActiveSequenceRunRequest(
                  sequenceRunId: 12,
                  imagingSessionId: 34,
                ).toJson(),
              ),
            ),
          );

      expect(response.statusCode, 200);
      verify(
        () => backend.sequencerSetActiveSequenceRunId(12, imagingSessionId: 34),
      ).called(1);
    },
  );
}
