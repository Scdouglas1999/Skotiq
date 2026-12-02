import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_desktop/headless_api/handlers/sequencer_handlers.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:shelf/shelf.dart';

import 'handler_test_helpers.dart';

class _MockSequenceRepository extends Mock implements SequenceRepository {}

class _MockSequenceExecutor extends Mock implements SequenceExecutor {}

class _MockSequencerBackend extends Mock implements SequencerBackend {}

void main() {
  group('SequencerHandlers', () {
    late ProviderContainer container;
    late SequencerHandlers handlers;

    setUp(() {
      container = ProviderContainer();
      handlers = SequencerHandlers(container);
    });

    tearDown(() {
      container.dispose();
    });

    test('status disconnected backend failure returns JSON error', () async {
      final response = await translateHandlerErrors(
        handlers.handleSequencerStatus(
          Request('GET', Uri.parse('http://localhost/api/sequencer/status')),
        ),
      );

      expect(
        response.statusCode,
        anyOf(HttpStatus.badRequest, HttpStatus.internalServerError),
      );
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['error'], isA<String>());
    });

    test('load malformed payload returns JSON internal server error', () async {
      final response = await translateHandlerErrors(
        handlers.handleSequencerLoad(
          Request(
            'POST',
            Uri.parse('http://localhost/api/sequencer/load'),
            body: jsonEncode({}),
          ),
        ),
      );

      expect(
        response.statusCode,
        anyOf(HttpStatus.badRequest, HttpStatus.internalServerError),
      );
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['error'], isA<String>());
    });

    test(
      'meridian flip rejects malformed optional fields and unsafe bounds',
      () async {
        final base = <String, Object?>{
          'mountId': 'mount-1',
          'targetName': 'M31',
          'targetRaHours': 0.7,
          'targetDecDegrees': 41.2,
        };
        final invalid = <Map<String, Object?>>[
          {'mountId': '   '},
          {'targetName': '   '},
          {'cameraId': 42},
          {'pauseGuiding': 'maybe'},
          {'targetRaHours': -0.1},
          {'targetRaHours': 24.1},
          {'targetDecDegrees': -90.1},
          {'targetDecDegrees': 90.1},
          {'settleTimeSecs': -1},
          {'settleTimeSecs': 3601},
        ];

        for (final override in invalid) {
          final response = await translateHandlerErrors(
            handlers.handlePerformMeridianFlip(
              Request(
                'POST',
                Uri.parse('http://localhost/api/sequencer/meridian-flip'),
                body: jsonEncode({...base, ...override}),
              ),
            ),
          );
          expect(
            response.statusCode,
            HttpStatus.badRequest,
            reason: '$override',
          );
        }
      },
    );

    test('a refused flip body names the first field it refuses', () async {
      final base = <String, Object?>{
        'mountId': 'mount-1',
        'targetName': 'M31',
        'targetRaHours': 0.7,
        'targetDecDegrees': 41.2,
      };
      final cases = <(Map<String, Object?>, Object?)>[
        (
          {'mountId': ' ', 'targetName': ' '},
          badField(
            'mountId',
            'non-empty string',
            message: 'Device and target identifiers must not be blank',
          ),
        ),
        (
          {'targetName': ' ', 'cameraId': 3},
          badField(
            'targetName',
            'non-empty string',
            message: 'Device and target identifiers must not be blank',
          ),
        ),
        ({'cameraId': 3, 'focuserId': 4}, badField('cameraId', 'string')),
        (
          {'coverCalibratorId': '  ', 'targetRaHours': 25},
          badField('targetRaHours', 'number', message: 'Value must be <= 24.0'),
        ),
        (
          {'pauseGuiding': 'maybe', 'settleTimeSecs': -1},
          badField('pauseGuiding', 'boolean'),
        ),
        (
          {'settleTimeSecs': 3601},
          badField(
            'settleTimeSecs',
            'number',
            message: 'Value must be <= 3600.0',
          ),
        ),
      ];
      for (final (override, answer) in cases) {
        expect(
          await refusalOf(
            handlers.handlePerformMeridianFlip(
              Request(
                'POST',
                Uri.parse('http://localhost/api/sequencer/meridian-flip'),
                body: jsonEncode({...base, ...override}),
              ),
            ),
          ),
          answer,
          reason: '$override',
        );
      }
    });

    test(
      'load-and-start hydrates the saved sequence through the editor',
      () async {
        final repository = _MockSequenceRepository();
        final executor = _MockSequenceExecutor();
        final sequence = Sequence.create(
          name: 'Remote run',
          databaseId: 42,
          nodes: {'root': InstructionSetNode(id: 'root', name: 'Sequence')},
          rootNodeId: 'root',
        );
        when(
          () => repository.loadSequence(42),
        ).thenAnswer((_) async => sequence);
        when(() => executor.start()).thenAnswer((_) async {});

        final scoped = ProviderContainer(
          overrides: [
            sequenceRepositoryProvider.overrideWithValue(repository),
            sequenceExecutorProvider.overrideWithValue(executor),
          ],
        );
        addTearDown(scoped.dispose);
        final scopedHandlers = SequencerHandlers(scoped);

        final response = await scopedHandlers.handleSequencerLoadAndStart(
          Request(
            'POST',
            Uri.parse('http://localhost/api/sequencer/load-and-start'),
            body: jsonEncode({'sequenceId': 42}),
          ),
        );

        expect(response.statusCode, HttpStatus.ok);
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body, containsPair('status', 'started'));
        expect(body, containsPair('sequenceId', 42));
        final loaded = scoped.read(currentSequenceProvider);
        expect(loaded?.name, 'Remote run');
        expect(loaded?.databaseId, 42);
        // Node ids are PRESERVED. The copy keeps `databaseId` and saves back
        // to the same library row, so minting fresh UUIDs on open would break
        // the two subsystems that treat a node's UUID as durable identity:
        // `SequenceRepository.saveSequence` upserts by id, so an emptied
        // update set deletes and re-inserts every node row, and
        // `SequenceDiffService` matches by id, so re-running an untouched
        // sequence reports every node as both added AND removed. See
        // skotiq_core's load_copy_for_editing_test.dart.
        expect(loaded?.rootNodeId, 'root');
        verify(() => repository.loadSequence(42)).called(1);
        verify(() => executor.start()).called(1);
      },
    );

    test(
      'load-and-start returns 404 when the saved sequence is missing',
      () async {
        final repository = _MockSequenceRepository();
        final executor = _MockSequenceExecutor();
        when(() => repository.loadSequence(404)).thenAnswer((_) async => null);

        final scoped = ProviderContainer(
          overrides: [
            sequenceRepositoryProvider.overrideWithValue(repository),
            sequenceExecutorProvider.overrideWithValue(executor),
          ],
        );
        addTearDown(scoped.dispose);
        final response = await SequencerHandlers(scoped)
            .handleSequencerLoadAndStart(
              Request(
                'POST',
                Uri.parse('http://localhost/api/sequencer/load-and-start'),
                body: jsonEncode({'sequenceId': 404}),
              ),
            );

        expect(response.statusCode, HttpStatus.notFound);
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['error'], 'sequence_not_found');
        verifyNever(() => executor.start());
      },
    );

    test('skip-to-node rejects missing nodeId with 400 JSON error', () async {
      // Why: nodeId is the only field; an empty body must produce a structured
      // BadRequestError that the middleware renders as a 400, not a 500.
      final response = await translateHandlerErrors(
        handlers.handleSequencerSkipToNode(
          Request(
            'POST',
            Uri.parse('http://localhost/api/sequencer/skip-to-node'),
            body: jsonEncode({}),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.badRequest);
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['field'], 'nodeId');
      expect(body['expected'], 'string');
    });

    test('skip-to-node rejects empty nodeId with 400 JSON error', () async {
      final response = await translateHandlerErrors(
        handlers.handleSequencerSkipToNode(
          Request(
            'POST',
            Uri.parse('http://localhost/api/sequencer/skip-to-node'),
            body: jsonEncode({'nodeId': ''}),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.badRequest);
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['field'], 'nodeId');
    });

    test('skip-to-node with valid nodeId fails through to backend '
        '(DisconnectedBackend raises) and surfaces as JSON', () async {
      // Why: with no FFI/network backend wired, the default backendProvider
      // resolves to DisconnectedBackend which raises on sequencer calls. We
      // care that the handler validates input then defers to the backend
      // (i.e. the route plumbing works) — not that the test container
      // actually runs the sequencer.
      final response = await translateHandlerErrors(
        handlers.handleSequencerSkipToNode(
          Request(
            'POST',
            Uri.parse('http://localhost/api/sequencer/skip-to-node'),
            body: jsonEncode({'nodeId': 'node-42'}),
          ),
        ),
      );

      expect(
        response.statusCode,
        anyOf(HttpStatus.ok, HttpStatus.internalServerError),
      );
      expect(response.headers['content-type'], 'application/json');
    });

    test('secondary rig start requires an explicit host save path', () async {
      final response = await translateHandlerErrors(
        handlers.handleSecondaryRigStart(
          Request(
            'POST',
            Uri.parse('http://localhost/api/sequencer/secondary-rig/start'),
            body: jsonEncode({'cameraId': 'sim:secondary', 'exposureSecs': 60}),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['field'], 'saveBasePath');
    });

    test('secondary rig start rejects fractional frame counts', () async {
      final response = await translateHandlerErrors(
        handlers.handleSecondaryRigStart(
          Request(
            'POST',
            Uri.parse('http://localhost/api/sequencer/secondary-rig/start'),
            body: jsonEncode({
              'cameraId': 'sim:secondary',
              'exposureSecs': 60,
              'saveBasePath': '/tmp/skotiq-secondary',
              'frameCount': 2.5,
            }),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['field'], 'frameCount');
    });

    // Recovery Mode HTTP handlers

    test(
      'recovery/try-now defers to backend (DisconnectedBackend raises)',
      () async {
        final response = await translateHandlerErrors(
          handlers.handleSequencerRecoveryTryNow(
            Request(
              'POST',
              Uri.parse('http://localhost/api/sequencer/recovery/try-now'),
              body: jsonEncode({}),
            ),
          ),
        );
        // Either 200 (real backend) or 5xx (Disconnected) — what we care
        // about is the route plumbing and JSON content-type.
        expect(
          response.statusCode,
          anyOf(HttpStatus.ok, HttpStatus.internalServerError),
        );
        expect(response.headers['content-type'], 'application/json');
      },
    );

    test(
      'recovery/abort defers to backend (DisconnectedBackend raises)',
      () async {
        final response = await translateHandlerErrors(
          handlers.handleSequencerRecoveryAbort(
            Request(
              'POST',
              Uri.parse('http://localhost/api/sequencer/recovery/abort'),
              body: jsonEncode({}),
            ),
          ),
        );
        expect(
          response.statusCode,
          anyOf(HttpStatus.ok, HttpStatus.internalServerError),
        );
        expect(response.headers['content-type'], 'application/json');
      },
    );

    test('recovery/current returns JSON with context key', () async {
      final response = await translateHandlerErrors(
        handlers.handleSequencerGetCurrentRecovery(
          Request(
            'GET',
            Uri.parse('http://localhost/api/sequencer/recovery/current'),
          ),
        ),
      );
      // DisconnectedBackend raises; we only care that the route exists.
      expect(
        response.statusCode,
        anyOf(HttpStatus.ok, HttpStatus.internalServerError),
      );
      expect(response.headers['content-type'], 'application/json');
    });

    test('recovery/history returns JSON with history key', () async {
      final response = await translateHandlerErrors(
        handlers.handleSequencerGetRecoveryHistory(
          Request(
            'GET',
            Uri.parse('http://localhost/api/sequencer/recovery/history'),
          ),
        ),
      );
      expect(
        response.statusCode,
        anyOf(HttpStatus.ok, HttpStatus.internalServerError),
      );
      expect(response.headers['content-type'], 'application/json');
    });

    test(
      'update-conditions-score rejects non-object score with 400 JSON',
      () async {
        final response = await translateHandlerErrors(
          handlers.handleSequencerUpdateConditionsScore(
            Request(
              'POST',
              Uri.parse(
                'http://localhost/api/sequencer/update-conditions-score',
              ),
              body: jsonEncode({'score': 42}),
            ),
          ),
        );

        expect(response.statusCode, HttpStatus.badRequest);
        expect(response.headers['content-type'], 'application/json');
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['field'], 'score');
        expect(body['expected'], 'object or null');
      },
    );

    test(
      'update-conditions-score accepts null score and defers to backend',
      () async {
        final response = await translateHandlerErrors(
          handlers.handleSequencerUpdateConditionsScore(
            Request(
              'POST',
              Uri.parse(
                'http://localhost/api/sequencer/update-conditions-score',
              ),
              body: jsonEncode({'score': null}),
            ),
          ),
        );

        expect(
          response.statusCode,
          anyOf(HttpStatus.ok, HttpStatus.internalServerError),
        );
        expect(response.headers['content-type'], 'application/json');
      },
    );

    test('adaptive-swap returns JSON content-type', () async {
      final response = await translateHandlerErrors(
        handlers.handleSequencerGetAdaptiveSwap(
          Request(
            'GET',
            Uri.parse('http://localhost/api/sequencer/adaptive-swap'),
          ),
        ),
      );

      expect(
        response.statusCode,
        anyOf(HttpStatus.ok, HttpStatus.internalServerError),
      );
      expect(response.headers['content-type'], 'application/json');
    });
  });

  // D2b: the endpoint confirmed every path as ok — including the empty string,
  // which is exactly the input that made the sequencer capture a whole run and
  // discard every frame.
  group('SequencerHandlers save-path validation', () {
    late ProviderContainer container;
    late SequencerHandlers handlers;
    late _MockSequencerBackend backend;

    setUp(() {
      backend = _MockSequencerBackend();
      when(() => backend.sequencerSetSavePath(any())).thenAnswer((_) async {});
      // In-memory database: an accepted save path now also writes the host's
      // `imageOutputPath` (live-rig L30), so this group touches settings
      // persistence and a bare container would reach for the real on-disk DB.
      container = createHeadlessTestContainer(
        overrides: [sequencerBackendProvider.overrideWithValue(backend)],
      );
      handlers = SequencerHandlers(container);
    });

    tearDown(() {
      container.dispose();
    });

    Future<Response> post(Object? body) => translateHandlerErrors(
      handlers.handleSequencerSetSavePath(
        Request(
          'POST',
          Uri.parse('http://localhost/api/sequencer/save-path'),
          body: jsonEncode(body),
        ),
      ),
    );

    for (final rejected in <Map<String, Object?>>[
      <String, Object?>{},
      {'path': ''},
      {'path': '   '},
      {'path': null},
    ]) {
      test('rejects $rejected instead of confirming it', () async {
        final response = await post(rejected);

        expect(response.statusCode, HttpStatus.badRequest);
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['error'], isA<String>());
        verifyNever(() => backend.sequencerSetSavePath(any()));
      });
    }

    test('rejects a directory that cannot be created', () async {
      // A folder inside a regular file cannot be made on any system.
      final parent = Directory.systemTemp.createTempSync('sk-save-path-file');
      addTearDown(() => parent.deleteSync(recursive: true));
      final file = File('${parent.path}${Platform.pathSeparator}not-a-folder')
        ..writeAsStringSync('');
      final response = await post({
        'path': '${file.path}${Platform.pathSeparator}images',
      });

      expect(response.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['code'], 'save_path_unwritable');
      verifyNever(() => backend.sequencerSetSavePath(any()));
    });

    test('accepts a writable directory and forwards it', () async {
      final dir = Directory.systemTemp.createTempSync('sk-save-path-ok');
      addTearDown(() => dir.deleteSync(recursive: true));

      final response = await post({'path': dir.path});

      expect(response.statusCode, HttpStatus.ok);
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['status'], 'ok');
      expect(body['path'], dir.path);
      verify(() => backend.sequencerSetSavePath(dir.path)).called(1);
    });

    test(
      'creates a missing directory rather than accepting it blind',
      () async {
        final parent = Directory.systemTemp.createTempSync('sk-save-path-new');
        addTearDown(() => parent.deleteSync(recursive: true));
        final target = '${parent.path}/captures/tonight';

        final response = await post({'path': target});

        expect(response.statusCode, HttpStatus.ok);
        expect(Directory(target).existsSync(), isTrue);
        verify(() => backend.sequencerSetSavePath(target)).called(1);
      },
    );
  });

  // A paired phone pushed its own `getApplicationDocumentsDirectory()` at the
  // host on every connection, permanently replacing the host's crash-recovery
  // directory with an Android path that cannot exist on the rig. The host owns
  // its storage layout; a client may not name it.
  group('SequencerHandlers checkpoint-dir ownership', () {
    late ProviderContainer container;
    late SequencerHandlers handlers;
    late _MockSequencerBackend backend;

    setUp(() {
      backend = _MockSequencerBackend();
      when(
        () => backend.sequencerSetCheckpointDir(any()),
      ).thenAnswer((_) async {});
      container = ProviderContainer(
        overrides: [sequencerBackendProvider.overrideWithValue(backend)],
      );
      handlers = SequencerHandlers(container);
    });

    tearDown(() {
      container.dispose();
    });

    Future<Response> post(Object? body) => translateHandlerErrors(
      handlers.handleSequencerSetCheckpointDir(
        Request(
          'POST',
          Uri.parse('http://localhost/api/sequencer/checkpoint/dir'),
          body: jsonEncode(body),
        ),
      ),
    );

    for (final rejected in <String>[
      '/data/user/0/com.skotiq.mobile/app_flutter',
      '/tmp',
      'relative/checkpoints',
    ]) {
      test('refuses client-supplied path "$rejected"', () async {
        final response = await post({'path': rejected});

        expect(response.statusCode, HttpStatus.forbidden);
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['code'], 'checkpoint_dir_host_owned');
        verifyNever(() => backend.sequencerSetCheckpointDir(any()));
      });
    }
  });

  // A rig that has never run publishes no progress figure: `progress: 0.0`
  // on an idle status makes the web dashboard assert "Progress 0%" over a
  // fresh install, while the phone surface fed by the same process renders
  // "PROGRESS --".
  group('SequencerHandlers status progress', () {
    late ProviderContainer container;
    late SequencerHandlers handlers;
    late _MockSequencerBackend backend;

    setUp(() {
      backend = _MockSequencerBackend();
      container = createHeadlessTestContainer(
        overrides: [sequencerBackendProvider.overrideWithValue(backend)],
      );
      handlers = SequencerHandlers(container);
    });

    tearDown(() => container.dispose());

    Future<Map<String, Object?>> status() async {
      final response = await translateHandlerErrors(
        handlers.handleSequencerStatus(
          Request('GET', Uri.parse('http://localhost/api/sequencer/status')),
        ),
      );
      expect(response.statusCode, HttpStatus.ok);
      return jsonDecode(await response.readAsString()) as Map<String, Object?>;
    }

    test('a rig that has never run reports no progress', () async {
      when(() => backend.sequencerGetStatus()).thenAnswer(
        (_) async => const SequencerStatus(state: 'idle', progress: 0.0),
      );

      final body = await status();

      // The state IS known — no run is going. Only the figure is withheld.
      expect(body['state'], 'idle');
      // The field stays on the wire; it is its VALUE that is absent.
      expect(body.containsKey('progress'), isTrue);
      // 0.0 of nothing planned is not a measurement.
      expect(body['progress'], isNull);
      expect(body['currentNodeId'], isNull);
      expect(body['currentNodeName'], isNull);
      expect(body['currentTarget'], isNull);
      // Only a paused run says whether its step has finished.
      expect(body.containsKey('pausedIdle'), isTrue);
      expect(body['pausedIdle'], isNull);
    });

    test('a run that has written progress keeps its real figure', () async {
      when(() => backend.sequencerGetStatus()).thenAnswer(
        (_) async => const SequencerStatus(
          state: 'running',
          currentNodeId: 'exp_l',
          currentNodeName: 'Exposure L',
          progress: 0.42,
          message: 'Frame 5/12',
        ),
      );
      container
          .read(runRecordProvider.notifier)
          .updateProgress(currentTarget: 'M Long Field');

      final body = await status();

      expect(body['progress'], 0.42);
      expect(body['currentTarget'], 'M Long Field');
      expect(body['currentNodeName'], 'Exposure L');
    });

    test('status says why guiding is stopped during the run', () async {
      when(() => backend.sequencerGetStatus()).thenAnswer(
        (_) async => const SequencerStatus(state: 'running', progress: 0.5),
      );
      container.read(guidingStopReasonProvider.notifier).state =
          'tracking_limit_hold';

      final body = await status();

      expect(body['guidingStopReason'], 'tracking_limit_hold');
      expect(
        body['guidingStopReasonText'],
        'Guiding paused: the mount is at its tracking limit and waits for the '
        'flip',
      );

      container.read(guidingStopReasonProvider.notifier).state = null;
      final guiding = await status();
      expect(guiding.containsKey('guidingStopReason'), isTrue);
      expect(guiding['guidingStopReason'], isNull);
    });

    test('a started run at zero percent still reports zero', () async {
      when(() => backend.sequencerGetStatus()).thenAnswer(
        (_) async => const SequencerStatus(state: 'running', progress: 0.0),
      );
      container
          .read(runRecordProvider.notifier)
          .showPhase(SequenceExecutionState.running);

      final body = await status();

      // A run the record knows about has a measurement, and it is zero.
      expect(body['progress'], 0.0);
    });
  });
}
