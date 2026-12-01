// A run loaded and started over the API gets the run's timers (elapsed
// ticker, checkpoint saver, disk watch) like a run started from the editor.

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/providers.dart';

import '../../mocks/mock_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart'
    as bridge_event;

/// A backend whose unstubbed members answer with a completed `Future<void>`,
/// so the launch's settings pushes run without stubbing each one.
class _PermissiveBackend extends MockBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    final result = super.noSuchMethod(invocation);
    return result ?? Future<void>.value();
  }
}

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

bridge_event.SkotiqEvent _sequencerEvent(String eventType) {
  return bridge_event.SkotiqEvent(
    timestamp: DateTime.now().millisecondsSinceEpoch,
    severity: bridge_event.EventSeverity.info,
    category: bridge_event.EventCategory.sequencer,
    eventType: eventType,
    data: const {},
  );
}

class _Settings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async =>
      const AppSettingsState(imageOutputPath: '/frames');
}

class _RoomyDisk implements DiskSpaceService {
  @override
  Future<DiskSpaceInfo> query(String path) async => DiskSpaceInfo(
    path: path,
    totalBytes: 500 << 30,
    freeBytes: 200 << 30,
    sampledAt: DateTime(2026, 11, 30),
  );
}

void main() {
  late MockBackend backend;
  late StreamController<bridge_event.SkotiqEvent> events;
  late SkotiqDatabase db;
  late ProviderContainer container;

  setUp(() async {
    backend = _PermissiveBackend();
    events = StreamController<bridge_event.SkotiqEvent>.broadcast();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    when(
      () => backend.polarAlignmentEvents,
    ).thenAnswer((_) => const Stream.empty());
    when(
      () => backend.sequencerSetActiveSequenceRunId(
        any(),
        imagingSessionId: any(named: 'imagingSessionId'),
      ),
    ).thenAnswer((_) async {});
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        backendProvider.overrideWith(
          (ref) => _TestBackendNotifier(ref, backend),
        ),
        appSettingsProvider.overrideWith(_Settings.new),
        diskSpaceServiceProvider.overrideWithValue(_RoomyDisk()),
      ],
    );
    await container.read(appSettingsProvider.future);
  });

  tearDown(() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    container.dispose();
    await events.close();
    await db.close();
  });

  test('a run loaded over the API watches the disk until it ends', () async {
    final executor = container.read(sequenceExecutorProvider);
    final guard = container.read(diskSpaceGuardProvider);

    await executor.startLoadedRun(label: const LoadedRunLabel(name: 'loaded'));
    expect(guard.runIsWatching, isTrue);

    events.add(
      bridge_event.SkotiqEvent(
        timestamp: DateTime.now().millisecondsSinceEpoch,
        severity: bridge_event.EventSeverity.info,
        category: bridge_event.EventCategory.sequencer,
        eventType: 'Completed',
        data: const {},
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await executor.terminalCleanupSettledForTest;
    expect(guard.runIsWatching, isFalse);
  });
}
