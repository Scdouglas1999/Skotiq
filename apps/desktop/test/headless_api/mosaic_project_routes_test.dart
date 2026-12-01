// The imaging host serves its durable mosaic projects at
// `/api/mosaic/projects`: a linked client creates, reads, captures,
// integrates and stitches them there, and draws their masters' previews from
// the host's files.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show MosaicStartCorner;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_desktop/headless_api/handlers/mosaic_handlers.dart';
import 'package:skotiq_desktop/headless_api/job_manager.dart';
import 'package:skotiq_remote_protocol/wire.dart' show JobState;
import 'package:shelf/shelf.dart';

import 'handler_test_helpers.dart';

Request _get(String path) => Request('GET', Uri.parse('http://localhost$path'));

Request _post(String path, Object body) =>
    Request('POST', Uri.parse('http://localhost$path'), body: jsonEncode(body));

Future<Map<String, dynamic>> _json(Future<Response> response) async {
  final answered = await translateHandlerErrors(response);
  final body = await answered.readAsString();
  expect(answered.statusCode, HttpStatus.ok, reason: body);
  return jsonDecode(body) as Map<String, dynamic>;
}

/// A workflow whose integration, stitching and masters the test sets.
class _FakeWorkflow implements MosaicProjectWorkflow {
  MosaicProjectSnapshot snapshot = const MosaicProjectSnapshot();
  final integrated = Completer<List<MosaicPanelIntegrationOutcome>>();
  final stitched = <int>[];

  @override
  Future<MosaicProjectSnapshot> load(int projectId) async => snapshot;

  @override
  Future<List<MosaicPanelIntegrationOutcome>> integratePanels(
    int projectId, {
    required IntegrationSettings settings,
  }) => integrated.future;

  @override
  Future<void> stitchProject(int projectId) async => stitched.add(projectId);

  @override
  Future<List<MosaicProject>> listProjects() async => const [];

  @override
  Future<int> createProject(MosaicProjectDesign design) =>
      throw UnimplementedError();

  @override
  Future<void> startCapture(
    int projectId, {
    required MosaicCaptureLauncher launcher,
  }) => throw UnimplementedError();
}

Future<Job> _settled(JobManager jobs, String jobId) async {
  for (var i = 0; i < 200; i++) {
    final job = jobs.get(jobId)!;
    if (job.state != JobState.queued && job.state != JobState.running) {
      return job;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('job $jobId did not finish');
}

void main() {
  const design = MosaicProjectDesign(
    name: 'Veil',
    centerRaHours: 20.85,
    centerDecDegrees: 31.2,
    rows: 1,
    cols: 2,
    overlapPercent: 15,
    positionAngleDeg: 10,
    panelWidthArcmin: 120,
    panelHeightArcmin: 80,
    startCorner: MosaicStartCorner.topRight,
    serpentine: false,
  );

  group('on the host database', () {
    late ProviderContainer container;
    late MosaicHandlers handlers;

    setUp(() {
      container = createHeadlessTestContainer(
        overrides: [
          mosaicArtifactsBaseDirProvider.overrideWith(
            (ref) async => '/data/skotiq_mosaic',
          ),
        ],
      );
      addTearDown(container.dispose);
      handlers = MosaicHandlers(
        container,
        jobManager: JobManager(emitEvent: (_) {}),
      );
    });

    test('a created project lists, reads and resolves its capture', () async {
      final created = await _json(
        handlers.handleCreateProject(
          _post('/api/mosaic/projects', {
            'design': MosaicProjectWire.design(design),
          }),
        ),
      );
      final id = created['projectId'] as int;

      final listed = await _json(
        handlers.handleListProjects(_get('/api/mosaic/projects')),
      );
      final projects = [
        for (final p in listed['projects'] as List)
          MosaicProjectWire.projectFrom(p as Map<String, dynamic>),
      ];
      expect([for (final p in projects) p.id], [id]);

      final read = MosaicProjectWire.snapshotFrom(
        await _json(
          handlers.handleGetProject(_get('/api/mosaic/projects/$id'), '$id'),
        ),
      );
      expect(read.project!.name, 'Veil');
      expect(read.project!.startCorner, MosaicStartCorner.topRight);
      expect(read.project!.serpentine, isFalse);
      expect(read.panels, hasLength(2));
      expect(read.project!.status, MosaicProjectStatus.planning);

      final capture = MosaicProjectWire.captureRequestFrom(
        await _json(
          handlers.handleCaptureRequest(
            _get('/api/mosaic/projects/$id/capture'),
            '$id',
          ),
        ),
      );
      expect(capture.panelTargetIds.keys, [0, 1]);
      expect(capture.panelTargetIds.values.toSet(), hasLength(2));

      await _json(
        handlers.handleMarkCapturing(
          _post('/api/mosaic/projects/$id/capture', const {}),
          '$id',
        ),
      );
      final after = MosaicProjectWire.snapshotFrom(
        await _json(
          handlers.handleGetProject(_get('/api/mosaic/projects/$id'), '$id'),
        ),
      );
      expect(after.project!.status, MosaicProjectStatus.capturing);
      expect(
        {for (final p in after.panels) p.status},
        {MosaicPanelStatus.capturing},
      );
    });

    test('capture of a missing or unready project is refused', () async {
      final missing = await translateHandlerErrors(
        handlers.handleCaptureRequest(
          _get('/api/mosaic/projects/99/capture'),
          '99',
        ),
      );
      expect(missing.statusCode, HttpStatus.notFound);
      expect(
        (jsonDecode(await missing.readAsString()) as Map)['code'],
        'mosaic_project_not_found',
      );

      final id = await container
          .read(mosaicProjectsDaoProvider)
          .create(
            name: 'Empty',
            rows: 1,
            cols: 1,
            overlapPct: 10,
            positionAngleDeg: 0,
          );
      final unready = await translateHandlerErrors(
        handlers.handleMarkCapturing(
          _post('/api/mosaic/projects/$id/capture', const {}),
          '$id',
        ),
      );
      expect(unready.statusCode, HttpStatus.conflict);
      expect(
        (jsonDecode(await unready.readAsString()) as Map)['code'],
        'mosaic_capture_not_ready',
      );
    });

    test('a project the host does not have is a 404', () async {
      final response = await translateHandlerErrors(
        handlers.handleGetProject(_get('/api/mosaic/projects/99'), '99'),
      );
      expect(response.statusCode, HttpStatus.notFound);
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['code'], 'mosaic_project_not_found');
    });
  });

  group('with a set workflow', () {
    late _FakeWorkflow workflow;
    late JobManager jobs;
    late MosaicHandlers handlers;
    late Directory temp;

    setUp(() {
      workflow = _FakeWorkflow();
      jobs = JobManager(emitEvent: (_) {});
      final container = createHeadlessTestContainer(
        overrides: [mosaicProjectWorkflowProvider.overrideWithValue(workflow)],
      );
      addTearDown(container.dispose);
      handlers = MosaicHandlers(container, jobManager: jobs);
      temp = Directory.systemTemp.createTempSync('mosaic_routes_');
      addTearDown(() => temp.deleteSync(recursive: true));
    });

    IntegratedMaster master(int id, String? preview) => IntegratedMaster(
      id: id,
      targetId: null,
      name: 'm$id',
      masterFitsPath: null,
      previewPngPath: preview,
      sidecarPath: null,
      rejectionMapPath: null,
      status: IntegratedMasterStatus.finalized,
      accumulationMode: AccumulationMode.batch,
      channels: 1,
      width: 10,
      height: 10,
      frameCount: 1,
      totalIntegrationSeconds: 60,
      filter: null,
      settingsJson: '{}',
      statsJson: '{}',
      createdAt: DateTime.utc(2026, 12),
      updatedAt: DateTime.utc(2026, 12),
    );

    MosaicProject project() => MosaicProject(
      id: 7,
      name: 'Veil',
      rows: 1,
      cols: 1,
      overlapPct: 10,
      positionAngleDeg: 0,
      status: MosaicProjectStatus.complete,
      outputMasterId: 90,
      createdAt: DateTime.utc(2026, 12),
      updatedAt: DateTime.utc(2026, 12),
    );

    test('integration runs as a job whose result is the outcomes', () async {
      final started = await _json(
        handlers.handleIntegrateProject(
          _post('/api/mosaic/projects/7/integrate', {
            'settings': IntegrationSettings.defaults.toJson(),
          }),
          '7',
        ),
      );
      expect(started['operation'], 'mosaic.integrate');
      workflow.integrated.complete(const [
        MosaicPanelIntegrationOutcome(
          panelId: 101,
          panelIndex: 0,
          integratedMasterId: 55,
          status: MosaicPanelStatus.integrated,
          subCount: 9,
        ),
      ]);

      final job = await _settled(jobs, started['jobId'] as String);
      expect(job.state, JobState.succeeded);
      final outcome = MosaicProjectWire.outcomeFrom(
        ((job.result!['outcomes'] as List).single as Map)
            .cast<String, dynamic>(),
      );
      expect(outcome.integratedMasterId, 55);
      expect(outcome.subCount, 9);
    });

    test('an integration cancelled while it runs ends cancelled', () async {
      final started = await _json(
        handlers.handleIntegrateProject(
          _post('/api/mosaic/projects/7/integrate', const {}),
          '7',
        ),
      );
      final jobId = started['jobId'] as String;
      jobs.cancel(jobId);
      workflow.integrated.complete(const []);

      final job = await _settled(jobs, jobId);
      expect(job.state, JobState.cancelled);
      expect(job.result, isNull);
    });

    test('stitching runs as a job', () async {
      final started = await _json(
        handlers.handleStitchProject(
          _post('/api/mosaic/projects/7/stitch', const {}),
          '7',
        ),
      );
      expect(started['operation'], 'mosaic.stitch');
      final job = await _settled(jobs, started['jobId'] as String);
      expect(job.state, JobState.succeeded);
      expect(workflow.stitched, [7]);
    });

    test('a master preview streams only for a master of the project', () async {
      final png = File('${temp.path}/stitched.png')
        ..writeAsBytesSync([137, 80, 78, 71]);
      workflow.snapshot = MosaicProjectSnapshot(
        project: project(),
        stitchedMaster: master(90, png.path),
        panelMasters: {55: master(55, null)},
      );

      final response = await translateHandlerErrors(
        handlers.handleMasterPreview(
          _get('/api/mosaic/projects/7/masters/90/preview'),
          '7',
          '90',
        ),
      );
      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['content-type'], 'image/png');
      expect(await response.read().expand((chunk) => chunk).toList(), [
        137,
        80,
        78,
        71,
      ]);

      for (final other in ['55', '91']) {
        final missing = await translateHandlerErrors(
          handlers.handleMasterPreview(
            _get('/api/mosaic/projects/7/masters/$other/preview'),
            '7',
            other,
          ),
        );
        expect(missing.statusCode, HttpStatus.notFound, reason: other);
      }
    });
  });
}
