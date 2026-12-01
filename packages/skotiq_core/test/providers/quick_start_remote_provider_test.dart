import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import '../harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _PinnedBackendNotifier extends BackendNotifier {
  _PinnedBackendNotifier(super.ref, SkotiqBackend backend) {
    // ignore: invalid_use_of_protected_member
    state = backend;
  }
}

Map<String, dynamic> _sessionJson({
  required int id,
  required String status,
  required DateTime startTime,
}) => {
  'id': id,
  'name': 'Andromeda night',
  'targetId': 8,
  'sequenceId': 9,
  'startTime': startTime.toUtc().toIso8601String(),
  'endTime': startTime.add(const Duration(hours: 2)).toUtc().toIso8601String(),
  'totalExposures': 20,
  'successfulExposures': 10,
  'failedExposures': 1,
  'totalIntegrationSecs': 3600,
  'autofocusCount': 1,
  'status': status,
};

/// A linked host with [sessions] recorded, the M31 target and sequence, and a
/// resumable checkpoint of that sequence.
_MockNetworkBackend _host(List<Map<String, dynamic>> sessions) {
  final now = DateTime.now().toUtc().toIso8601String();
  final backend = _MockNetworkBackend();
  when(
    () => backend.host.imagingRecords.getAllSessions(),
  ).thenAnswer((_) async => sessions);
  when(() => backend.host.imagingRecords.getAllTargets()).thenAnswer(
    (_) async => [
      {
        'id': 8,
        'name': 'M31',
        'ra': 0.71,
        'dec': 41.27,
        'createdAt': now,
        'updatedAt': now,
      },
    ],
  );
  when(() => backend.host.sequences.getSequenceList()).thenAnswer(
    (_) async => [
      {'id': 9, 'name': 'M31 sequence', 'createdAt': now, 'updatedAt': now},
    ],
  );
  when(() => backend.getProfiles()).thenAnswer((_) async => const []);
  when(() => backend.getCheckpointInfo()).thenAnswer(
    (_) async => CheckpointInfo(
      sequenceName: 'M31 sequence',
      timestamp: DateTime.now(),
      completedExposures: 12,
      completedIntegrationSecs: 4200,
      canResume: true,
      ageSeconds: 30,
      imagingSessionId: 7,
    ),
  );
  return backend;
}

ProviderContainer _container(SkotiqBackend backend) {
  final container = ProviderContainer(
    overrides: [
      backendProvider.overrideWith(
        (ref) => _PinnedBackendNotifier(ref, backend),
      ),
      databaseProvider.overrideWith(
        (ref) => throw StateError('controller database was accessed'),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  test('a linked client offers the host run the host itself offers', () async {
    final now = DateTime.now();
    final backend = _host([
      _sessionJson(
        id: 7,
        status: 'interrupted',
        startTime: now.subtract(const Duration(hours: 3)),
      ),
    ]);
    final container = _container(backend);

    final context = await container.read(quickStartContextProvider.future);

    expect(context, isNotNull);
    expect(context!.sessionId, 7);
    expect(context.targetName, 'M31');
    expect(context.sequenceName, 'M31 sequence');
    expect(context.completedFrames, 12);
    expect(
      context.totalFrames,
      0,
      reason:
          'the host serves no plan total; the frames taken are not a total, '
          'and as one they read as a finished run',
    );
    expect(context.progressPercentage, 0);
    expect(context.canResumeFromCheckpoint, isTrue);
    verify(() => backend.getCheckpointInfo()).called(1);
  });

  test('a linked client offers nothing when the newest host run cannot be '
      'continued', () async {
    final now = DateTime.now();
    final container = _container(
      _host([
        _sessionJson(
          id: 99,
          status: 'aborted',
          startTime: now.subtract(const Duration(minutes: 30)),
        ),
        _sessionJson(
          id: 7,
          status: 'completed',
          startTime: now.subtract(const Duration(hours: 3)),
        ),
      ]),
    );

    expect(await container.read(quickStartContextProvider.future), isNull);
  });

  test('a linked client offers nothing while a host run is active', () async {
    final now = DateTime.now();
    final container = _container(
      _host([
        _sessionJson(
          id: 12,
          status: 'active',
          startTime: now.subtract(const Duration(minutes: 5)),
        ),
        _sessionJson(
          id: 7,
          status: 'interrupted',
          startTime: now.subtract(const Duration(hours: 3)),
        ),
      ]),
    );

    expect(await container.read(quickStartContextProvider.future), isNull);
  });

  for (final role in [LaunchRole.linkedClient, LaunchRole.mobile]) {
    test('a ${role.name} client before its link reads no run of its own '
        'machine', () async {
      final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.sessionsDao.createSession(
        ImagingSessionsCompanion.insert(
          startTime: DateTime.now().subtract(const Duration(hours: 1)),
          status: const Value('interrupted'),
          successfulExposures: const Value(4),
        ),
      );
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          launchRoleProvider.overrideWithValue(role),
          backendProvider.overrideWith(
            (ref) => _PinnedBackendNotifier(ref, DisconnectedBackend()),
          ),
        ],
      );
      addTearDown(container.dispose);

      await expectLater(
        container.read(quickStartContextProvider.future),
        throwsA(isA<HostNotLinkedException>()),
      );
    });
  }
}
