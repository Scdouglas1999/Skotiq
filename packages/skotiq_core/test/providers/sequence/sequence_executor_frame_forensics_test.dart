// A frame the run's grader rejects leaves a forensic record beside its
// captured_images row: the classifier's likely cause, its evidence and the
// conditions at capture, as the FrameRejected event carries them. The frame
// inspector and the forensics panel read only that record.

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../harness/sequencer_wire.dart';
import '../../mocks/mock_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart'
    as bridge_event;

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

const _exposureNodeId = 'exposure-node-1';

Sequence _sequence() {
  final target = TargetHeaderNode(
    id: 'target-1',
    name: 'M51',
    targetName: 'M51',
    raHours: 13.5,
    decDegrees: 47.2,
  );
  final exposure = ExposureNode(
    id: _exposureNodeId,
    name: 'Lights',
    parentId: target.id,
    durationSecs: 60,
    count: 4,
  );
  return Sequence.create(
    name: 'Forensics',
    nodes: {
      target.id: target.copyWith(childIds: [exposure.id]),
      exposure.id: exposure,
    },
    rootNodeId: target.id,
  );
}

bridge_event.SkotiqEvent _rejected() => sequencerWireEvent(
  bridge.SequencerEvent.frameRejected(
    nodeId: _exposureNodeId,
    frame: 2,
    total: 4,
    reason: 'star count 12 below 40',
    hfr: 3.1,
    eccentricity: 0.42,
    starCount: 12,
    rejectPath: '/captures/m51/reject/frame_0002.fits',
    consecutiveRejects: 1,
    acceptedTotal: 1,
    rejectedTotal: 1,
    likelyCauseLabel: LikelyCause.cloudPassage.label,
    evidence: const ['sky brightness fell 1.2 mag in 3 frames'],
    skyBrightnessAtCapture: 19.4,
    cloudCoverAtCapture: 80,
    guideRmsAtCapture: 0.9,
    sensorTempAtCapture: -10,
    capture: testCapture(exposureSecs: 60),
  ),
);

void main() {
  setUpAll(registerMocktailFallbackValues);

  late MockBackend backend;
  late StreamController<bridge_event.SkotiqEvent> events;
  late SkotiqDatabase db;

  setUp(() {
    backend = MockBackend();
    events = StreamController<bridge_event.SkotiqEvent>.broadcast();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    when(
      () => backend.polarAlignmentEvents,
    ).thenAnswer((_) => const Stream.empty());
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await events.close();
    await db.close();
  });

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('a rejected frame is recorded with its likely cause', () async {
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        backendProvider.overrideWith(
          (ref) => _TestBackendNotifier(ref, backend),
        ),
      ],
    );
    addTearDown(container.dispose);
    final executor = container.read(sequenceExecutorProvider);
    container
        .read(currentSequenceProvider.notifier)
        .loadSequence(_sequence(), discardUnsaved: true);
    await container
        .read(sessionStateProvider.notifier)
        .startSession(targetName: 'M51');
    final sessionId = container.read(sessionStateProvider).dbSessionId!;

    executor.handleSequencerEventForTest(_rejected());
    await settle();

    final images = await db.imagesDao.getImagesForSession(sessionId);
    expect(images, hasLength(1));
    final image = images.single;
    expect(image.isAccepted, isFalse);

    final record = await container
        .read(forensicsServiceProvider)
        .loadForCapturedImage(image.id);
    expect(record, isNotNull, reason: 'no forensic record for the reject');
    expect(record!.likelyCause, LikelyCause.cloudPassage);
    expect(record.reason, 'star count 12 below 40');
    expect(record.evidence, ['sky brightness fell 1.2 mag in 3 frames']);
    expect(record.frameIndex, 2);
    expect(record.totalFrames, 4);
    expect(record.rejectPath, '/captures/m51/reject/frame_0002.fits');
    expect(record.nodeId, _exposureNodeId);
    expect(record.sessionId, '$sessionId');
    expect(record.hfr, 3.1);
    expect(record.starCount, 12);
    expect(record.environment.cloudCoverPercent, 80);
    expect(record.environment.sensorTempC, -10);
  });
}
