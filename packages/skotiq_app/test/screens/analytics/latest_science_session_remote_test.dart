// A linked client must answer "the newest session that holds light frames"
// the way the host does, or Analytics > Session opens on "Quick captures (no
// session selected)" on the client while the host opens on its last night.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../harness/harness.dart';
import '../../../../skotiq_core/test/harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('host and client open on the same session', () async {
    final db = mockDatabase();
    addTearDown(db.close);
    final host = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(host.dispose);

    Future<int> night(DateTime at,
        {required String type, int frames = 2}) async {
      final id = await host.read(sessionsDaoProvider).createSession(
            ImagingSessionsCompanion.insert(startTime: at),
          );
      for (var i = 0; i < frames; i++) {
        await host.read(imagesDaoProvider).createImage(
              CapturedImagesCompanion.insert(
                filePath: '/subs/$id-$i.fits',
                fileName: '$id-$i.fits',
                sessionId: Value(id),
                exposureDuration: 60,
                frameType: Value(type),
                capturedAt: at.add(Duration(minutes: i)),
              ),
            );
      }
      return id;
    }

    // The imaging run, then the end-of-night darks in a session of their own,
    // then quick captures outside any session.
    final imaging = await night(DateTime(2026, 11, 3, 18, 17), type: 'light');
    await night(DateTime(2026, 11, 3, 18, 33), type: 'dark', frames: 3);
    await host.read(imagesDaoProvider).createImage(
          CapturedImagesCompanion.insert(
            filePath: '/subs/snap.fits',
            fileName: 'snap.fits',
            exposureDuration: 3,
            frameType: const Value('light'),
            capturedAt: DateTime(2026, 11, 3, 19, 40),
          ),
        );

    expect(await host.read(scienceDefaultSessionProvider.future), imaging);

    // The client asks the host the same question and gets the host's answer.
    final backend = _MockNetworkBackend();
    when(() => backend.eventStream)
        .thenAnswer((_) => const Stream<SkotiqEvent>.empty());
    when(backend.host.science.scienceDefaultSession).thenAnswer(
      (_) => host.read(scienceDefaultSessionProvider.future),
    );
    final client = ProviderContainer(
      overrides: [
        backendProvider
            .overrideWith((ref) => TestBackendNotifier(ref, backend)),
        allSessionsProvider
            .overrideWith((ref) => Stream.value(const <ImagingSession>[])),
      ],
    );
    addTearDown(client.dispose);

    expect(await client.read(scienceDefaultSessionProvider.future), imaging);
  });
}
