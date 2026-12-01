import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/skotiq_astro.dart'
    show MosaicPanel, MosaicStartCorner;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:shelf/shelf.dart';

import '../job_manager.dart';
import '../response_helpers.dart';
import '../validation.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import '../route_table.dart';
import 'hub_error_status.dart';
import 'package:skotiq_core/utils.dart';

class MosaicHandlers implements RouteSource {
  @override
  Map<ApiEndpoint, Function> get routes => {
    MosaicApi.generatePanels: handleGeneratePanels,
    MosaicApi.generateSequence: handleGenerateSequence,
    MosaicApi.calculateArea: handleCalculateArea,
    MosaicApi.validateMosaic: handleValidateMosaic,
    MosaicApi.estimateTime: handleEstimateTime,
    MosaicApi.recommendExposure: handleRecommendExposure,
    MosaicApi.listProjects: handleListProjects,
    MosaicApi.createProject: handleCreateProject,
    MosaicApi.getProject: handleGetProject,
    MosaicApi.captureRequest: handleCaptureRequest,
    MosaicApi.markCapturing: handleMarkCapturing,
    MosaicApi.integrateProject: handleIntegrateProject,
    MosaicApi.stitchProject: handleStitchProject,
    MosaicApi.masterPreview: handleMasterPreview,
    MosaicApi.listCollaborative: handleListCollaborative,
    MosaicApi.joinCollaborativeMosaic: handleJoinCollaborativeMosaic,
    MosaicApi.getCollaborative: handleGetCollaborative,
    MosaicApi.publishCollaborative: handlePublishCollaborative,
    MosaicApi.joinCollaborative: handleJoinCollaborative,
    MosaicApi.collaborativeStatus: handleCollaborativeStatus,
    MosaicApi.claimPanel: handleClaimPanel,
    MosaicApi.releasePanel: handleReleasePanel,
    MosaicApi.forceReleasePanel: handleForceReleasePanel,
    MosaicApi.uploadPanel: handleUploadPanel,
    MosaicApi.assembleMosaic: handleAssembleMosaic,
    MosaicApi.downloadCollaborativeOutput: handleDownloadCollaborativeOutput,
  };

  final ProviderContainer container;
  final JobManager jobManager;

  MosaicHandlers(this.container, {required this.jobManager});

  LoggingService get _logger => container.read(loggingServiceProvider);

  void _logInfo(String message) =>
      _logger.info(message, source: 'MosaicHandlers');

  Future<Response> handleGeneratePanels(Request request) async {
    _logInfo('[API] POST /api/mosaic/generate-panels');
    final payload = await readJsonObject(request);
    final config = _parseMosaicConfig(requireObject(payload, 'config'));

    const service = MosaicService();
    final panels = service.generatePanels(config);

    return jsonOk({'panels': panels.map((p) => _panelToJson(p)).toList()});
  }

  Future<Response> handleGenerateSequence(Request request) async {
    _logInfo('[API] POST /api/mosaic/generate-sequence');
    final payload = await readJsonObject(request);

    final mosaicName = optionalString(payload, 'mosaicName') ?? 'Mosaic';
    final config = _parseMosaicConfig(requireObject(payload, 'config'));
    final exposure = _parseExposureSettings(requireObject(payload, 'exposure'));
    final optionsJson = optionalObject(payload, 'options');
    final options = optionsJson != null
        ? _parseSequenceOptions(optionsJson)
        : const MosaicSequenceOptions();

    const service = MosaicService();
    final nodes = service.createMosaicSequence(
      mosaicName: mosaicName,
      config: config,
      exposure: exposure,
      options: options,
    );

    // Find the root node ID
    String? rootNodeId;
    for (final entry in nodes.entries) {
      if (entry.value is InstructionSetNode) {
        final node = entry.value as InstructionSetNode;
        if (node.parentId == null) {
          rootNodeId = node.id;
          break;
        }
      }
    }

    return jsonOk({
      'sequence': {
        'name': mosaicName,
        'rootNodeId': rootNodeId,
        'nodes': nodes.map((key, node) => MapEntry(key, _nodeToJson(node))),
        'totalPanels': config.totalPanels,
        'estimatedTimeSecs': service.estimateMosaicTime(config, exposure),
      },
    });
  }

  Future<Response> handleCalculateArea(Request request) async {
    _logInfo('[API] POST /api/mosaic/calculate-area');
    final payload = await readJsonObject(request);
    final config = _parseMosaicConfig(requireObject(payload, 'config'));

    const service = MosaicService();
    final area = service.calculateMosaicArea(config);

    return jsonOk({
      'areaSquareDegrees': area,
      'totalPanels': config.totalPanels,
    });
  }

  Future<Response> handleValidateMosaic(Request request) async {
    _logInfo('[API] POST /api/mosaic/validate');
    final payload = await readJsonObject(request);
    final config = _parseMosaicConfig(requireObject(payload, 'config'));

    const service = MosaicService();
    final validation = service.validateMosaic(config);

    return jsonOk({
      'isValid': validation.isValid,
      'errors': validation.errors,
      'warnings': validation.warnings,
    });
  }

  Future<Response> handleEstimateTime(Request request) async {
    _logInfo('[API] POST /api/mosaic/estimate-time');
    final payload = await readJsonObject(request);

    final config = _parseMosaicConfig(requireObject(payload, 'config'));
    final exposure = _parseExposureSettings(requireObject(payload, 'exposure'));
    final overheadPerPanel =
        optionalDouble(payload, 'overheadPerPanelSecs') ?? 60.0;

    const service = MosaicService();
    final timeSecs = service.estimateMosaicTime(
      config,
      exposure,
      overheadPerPanelSecs: overheadPerPanel,
    );

    return jsonOk({
      'estimatedTimeSecs': timeSecs,
      'estimatedTimeHours': timeSecs / 3600,
      'totalPanels': config.totalPanels,
    });
  }

  Future<Response> handleRecommendExposure(Request request) async {
    final context = await container.read(
      smartNightExposureContextProvider.future,
    );
    final exposure = smartNightMosaicExposureSettings(context);
    final recommendation = context?.recommendForFilter(exposure.filterName);

    return jsonOk({
      'exposureSeconds': exposure.exposureSeconds,
      'exposuresPerPanel': exposure.exposuresPerPanel,
      'filterName': exposure.filterName,
      'binning': exposure.binning,
      'source': context == null ? 'fallback' : 'smart_night',
      if (recommendation != null) 'rationale': recommendation.rationale,
      if (recommendation != null)
        'caveats': [...context!.caveats, ...recommendation.caveats],
    });
  }

  // Collaborative Sky mosaics — let an unattended rig drive the whole
  // distributed flow (publish/claim/upload/assemble) over the hub.

  CollaborativeMosaicService get _collab =>
      container.read(collaborativeMosaicServiceProvider);

  /// Map a failure from a collaborative-hub service call to a wire error.
  /// Client/validation faults stay 4xx; a hub that is offline or returns an
  /// upstream 5xx surfaces as 5xx so the remote client can distinguish
  /// "fix your request" from "hub unavailable, retry".
  Response _collabError({
    required String code,
    required String message,
    required Object error,
  }) {
    return jsonError(
      code: code,
      message: '$message: $error',
      statusCode: _collabStatusFor(error),
    );
  }

  int _collabStatusFor(Object error) {
    if (error is ArgumentError) return 400;
    // A StateError out of the collaborative services is always a PRECONDITION
    // the caller can act on — "not published to a hub", "no integrated master
    // to upload", "not plate-solved", "only the owner may assemble". Reporting
    // 500 tells a remote client the appliance is broken and invites a blind
    // retry, when the remedy is on the caller's side.
    if (error is StateError) return 409;
    if (error is ConstellationException) {
      return hubStatusFor(error.kind, unknown: error.statusCode ?? 502);
    }
    return 500;
  }

  /// POST `/api/mosaic/projects/<projectId>/publish` — publish a durable
  /// panel grid to the hub as a claimable collaborative mosaic.
  Future<Response> handlePublishCollaborative(
    Request request,
    String projectId,
  ) async {
    _logInfo('[API] POST /api/mosaic/projects/$projectId/publish');
    final id = int.tryParse(projectId);
    if (id == null) {
      return jsonError(
        code: 'invalid_project_id',
        message: 'projectId must be an integer',
        statusCode: 400,
      );
    }
    try {
      final mosaic = await _collab.publishProject(id);
      return jsonOk({
        'mosaicId': mosaic.mosaicId,
        'status': mosaic.status.wire,
        'rows': mosaic.rows,
        'cols': mosaic.cols,
        'panels': mosaic.panels.length,
      });
    } catch (e) {
      return _collabError(
        code: 'mosaic_publish_failed',
        message: 'Failed to publish mosaic',
        error: e,
      );
    }
  }

  /// POST `/api/mosaic/projects/<projectId>/panels/<panelIndex>/claim` — claim
  /// a panel of the published mosaic via the hub baton.
  Future<Response> handleClaimPanel(
    Request request,
    String projectId,
    String panelIndex,
  ) async {
    _logInfo(
      '[API] POST /api/mosaic/projects/$projectId/panels/$panelIndex/claim',
    );
    final id = int.tryParse(projectId);
    final idx = int.tryParse(panelIndex);
    if (id == null || idx == null) {
      return jsonError(
        code: 'invalid_params',
        message: 'projectId and panelIndex must be integers',
        statusCode: 400,
      );
    }
    try {
      final claims = await _collab.claimPanels(id, [idx]);
      if (claims.isEmpty) {
        return jsonError(
          code: 'mosaic_panel_held',
          message: 'panel $idx is held by another rig or already uploaded',
          statusCode: 409,
        );
      }
      final claim = claims.first;
      return jsonOk({
        'mosaicId': claim.mosaicId,
        'panelIndex': claim.panelIndex,
        'claimToken': claim.claimToken,
        'expiresAt': claim.expiresAt?.toUtc().toIso8601String(),
      });
    } catch (e) {
      return _collabError(
        code: 'mosaic_claim_failed',
        message: 'Failed to claim panel',
        error: e,
      );
    }
  }

  /// POST `/api/mosaic/projects/<projectId>/panels/<panelIndex>/force-release`
  /// — owner/admin eviction of a squatting claim or a poisoned upload the
  /// per-account release cannot recover. Resets the panel to `pending` on the
  /// hub so a fresh rig can take the slot; the hub enforces that only the mosaic
  /// owner or an admin may do this (403 otherwise), and 404 when nothing was
  /// held.
  Future<Response> handleForceReleasePanel(
    Request request,
    String projectId,
    String panelIndex,
  ) async {
    _logInfo(
      '[API] POST /api/mosaic/projects/$projectId/panels/$panelIndex/'
      'force-release',
    );
    final id = int.tryParse(projectId);
    final idx = int.tryParse(panelIndex);
    if (id == null || idx == null) {
      return jsonError(
        code: 'invalid_params',
        message: 'projectId and panelIndex must be integers',
        statusCode: 400,
      );
    }
    try {
      final released = await _collab.forceReleasePanel(id, idx);
      return jsonOk({'panelIndex': idx, 'released': released});
    } catch (e) {
      return jsonError(
        code: 'mosaic_force_release_failed',
        message: 'Failed to force-release panel: $e',
        statusCode: 400,
      );
    }
  }

  /// POST `/api/mosaic/projects/<projectId>/panels/<panelIndex>/upload` —
  /// upload the claimed panel's locally-integrated master FITS to the hub.
  ///
  /// Consent gate: a panel master leaves the device only under an explicit
  /// sharing license + attribution choice. The optional body
  /// `{"license": "cc-by", "attributionConsent": true}` supplies that choice
  /// per-request; with no body the service falls back to the operator's
  /// PERSISTED mosaic-upload consent and fails the upload closed when none is
  /// recorded (rather than defaulting to a silent ccBy).
  Future<Response> handleUploadPanel(
    Request request,
    String projectId,
    String panelIndex,
  ) async {
    _logInfo(
      '[API] POST /api/mosaic/projects/$projectId/panels/$panelIndex/upload',
    );
    final id = int.tryParse(projectId);
    final idx = int.tryParse(panelIndex);
    if (id == null || idx == null) {
      return jsonError(
        code: 'invalid_params',
        message: 'projectId and panelIndex must be integers',
        statusCode: 400,
      );
    }
    // Optional explicit consent: both fields, or neither (defer to the
    // persisted record). A partial body is rejected by the service.
    ContributionLicense? license;
    bool? attributionConsent;
    final rawBody = await request.readAsString();
    if (rawBody.trim().isNotEmpty) {
      final Object? decoded;
      try {
        decoded = jsonDecode(rawBody);
      } on FormatException catch (e) {
        throw BadRequestError(
          field: 'body',
          expected: 'valid_json',
          message: 'Malformed JSON: ${e.message}',
        );
      }
      if (decoded is! Map<String, dynamic>) {
        throw BadRequestError(
          field: 'body',
          expected: 'json_object',
          message: 'Consent body must be a JSON object',
        );
      }
      final licenseWire = optionalString(decoded, 'license');
      if (licenseWire != null) {
        license = ContributionLicense.fromWire(
          licenseWire,
          fallback: ContributionLicense.private,
        );
      }
      attributionConsent = optionalBool(decoded, 'attributionConsent');
    }
    try {
      final panel = await _collab.uploadPanelMaster(
        id,
        idx,
        license: license,
        attributionConsent: attributionConsent,
      );
      return jsonOk({
        'panelIndex': panel.panelIndex,
        'status': panel.status,
        'uploaded': panel.uploaded,
      });
    } catch (e) {
      return _collabError(
        code: 'mosaic_upload_failed',
        message: 'Failed to upload panel master',
        error: e,
      );
    }
  }

  /// POST `/api/mosaic/projects/<projectId>/assemble` — owner-only central
  /// assembly: pull every panel master, stitch, and push the finished mosaic.
  Future<Response> handleAssembleMosaic(
    Request request,
    String projectId,
  ) async {
    _logInfo('[API] POST /api/mosaic/projects/$projectId/assemble');
    final id = int.tryParse(projectId);
    if (id == null) {
      return jsonError(
        code: 'invalid_project_id',
        message: 'projectId must be an integer',
        statusCode: 400,
      );
    }
    try {
      final outcome = await _collab.assembleMosaic(id);
      return jsonOk({
        'outputMasterId': outcome.outputMasterId,
        'panelCount': outcome.panelCount,
        'skipped': outcome.skips.length,
      });
    } catch (e) {
      return _collabError(
        code: 'mosaic_assemble_failed',
        message: 'Failed to assemble mosaic',
        error: e,
      );
    }
  }

  /// GET `/api/mosaic/collaborative` — discover open/claimable collaborative
  /// mosaics on the configured hub (the participant's entry point: pick a mosaic
  /// to join before claiming panels).
  Future<Response> handleListCollaborative(Request request) async {
    try {
      final mosaics = await _collab.listMosaics();
      return jsonOk({'mosaics': mosaics.map(_collabMosaicToJson).toList()});
    } catch (e) {
      return _collabError(
        code: 'mosaic_list_failed',
        message: 'Failed to list collaborative mosaics',
        error: e,
      );
    }
  }

  /// GET `/api/mosaic/collaborative/<mosaicId>` — one hub mosaic's live state
  /// (per-panel claim/upload/output), so a participant can inspect before
  /// joining or poll progress.
  Future<Response> handleGetCollaborative(
    Request request,
    String mosaicId,
  ) async {
    if (mosaicId.trim().isEmpty) {
      return jsonError(
        code: 'invalid_mosaic_id',
        message: 'mosaicId is required',
        statusCode: 400,
      );
    }
    try {
      final mosaic = await _collab.getMosaic(mosaicId);
      return jsonOk(_collabMosaicToJson(mosaic));
    } catch (e) {
      return _collabError(
        code: 'mosaic_get_failed',
        message: 'Failed to get mosaic $mosaicId',
        error: e,
      );
    }
  }

  /// POST `/api/mosaic/projects/<projectId>/join` — link this local project to a
  /// hub mosaic as a PARTICIPANT (body: `{"hubMosaicId": "..."}`). Prerequisite
  /// for a non-owner rig: without it, claim/upload reject with "not published to
  /// a hub", so an unattended participant rig cannot contribute.
  Future<Response> handleJoinCollaborative(
    Request request,
    String projectId,
  ) async {
    _logInfo('[API] POST /api/mosaic/projects/$projectId/join');
    final id = int.tryParse(projectId);
    if (id == null) {
      return jsonError(
        code: 'invalid_project_id',
        message: 'projectId must be an integer',
        statusCode: 400,
      );
    }
    final payload = await readJsonObject(request);
    final hubMosaicId = requireString(payload, 'hubMosaicId');
    try {
      await _collab.joinAsParticipant(id, hubMosaicId);
      return jsonOk({
        'projectId': id,
        'hubMosaicId': hubMosaicId,
        'collabRole': 'participant',
      });
    } catch (e) {
      return _collabError(
        code: 'mosaic_join_failed',
        message: 'Failed to join mosaic',
        error: e,
      );
    }
  }

  /// POST `/api/mosaic/collaborative/<mosaicId>/join` — join a DISCOVERED hub
  /// mosaic as a participant, creating the local project + panel mirror the
  /// claim/upload/output flow needs, and returning its new local `projectId`.
  ///
  /// This is the participant entry point for a rig that has no local project
  /// for a peer's mosaic — i.e. every non-owner. The project-scoped
  /// `/api/mosaic/projects/<id>/join` only LINKS an existing local project, so
  /// on its own it leaves a headless participant with no way in.
  /// Idempotent: re-joining a mosaic this device already mirrors returns the
  /// existing project id and never downgrades an owner's role.
  Future<Response> handleJoinCollaborativeMosaic(
    Request request,
    String mosaicId,
  ) async {
    _logInfo('[API] POST /api/mosaic/collaborative/$mosaicId/join');
    if (mosaicId.trim().isEmpty) {
      return jsonError(
        code: 'invalid_mosaic_id',
        message: 'mosaicId is required',
        statusCode: 400,
      );
    }
    try {
      final mosaic = await _collab.getMosaic(mosaicId);
      final projectId = await _collab.joinMosaicAsParticipant(mosaic);
      return jsonOk({
        'projectId': projectId,
        'hubMosaicId': mosaicId,
        'collabRole': 'participant',
        'panels': mosaic.panels.length,
      });
    } catch (e) {
      return _collabError(
        code: 'mosaic_join_failed',
        message: 'Failed to join mosaic $mosaicId',
        error: e,
      );
    }
  }

  /// POST `/api/mosaic/projects/<projectId>/panels/<panelIndex>/release` —
  /// give a panel this rig holds back to the pool.
  ///
  /// The counterpart to `claim`: a rig that claimed a panel it cannot finish
  /// (clouded out, target set, operator changed plan) must be able to hand the
  /// slot back immediately. Without it the claim squats until its hub-side TTL
  /// expires and only the mosaic owner can recover the slot via `force-release`
  /// — which a participant, by definition, cannot call.
  Future<Response> handleReleasePanel(
    Request request,
    String projectId,
    String panelIndex,
  ) async {
    _logInfo(
      '[API] POST /api/mosaic/projects/$projectId/panels/$panelIndex/release',
    );
    final id = int.tryParse(projectId);
    final idx = int.tryParse(panelIndex);
    if (id == null || idx == null) {
      return jsonError(
        code: 'invalid_params',
        message: 'projectId and panelIndex must be integers',
        statusCode: 400,
      );
    }
    try {
      final released = await _collab.releasePanel(id, idx);
      return jsonOk({'panelIndex': idx, 'released': released});
    } catch (e) {
      return _collabError(
        code: 'mosaic_release_failed',
        message: 'Failed to release panel',
        error: e,
      );
    }
  }

  /// GET `/api/mosaic/projects/<projectId>/status` — refresh + return the
  /// project's hub-side collaborative lifecycle (the owner polling for
  /// `assembling`, or a participant polling for `complete`).
  Future<Response> handleCollaborativeStatus(
    Request request,
    String projectId,
  ) async {
    final id = int.tryParse(projectId);
    if (id == null) {
      return jsonError(
        code: 'invalid_project_id',
        message: 'projectId must be an integer',
        statusCode: 400,
      );
    }
    try {
      final mosaic = await _collab.refreshStatus(id);
      if (mosaic == null) {
        return jsonError(
          code: 'mosaic_not_published',
          message: 'project $id is not published to a hub',
          statusCode: 404,
        );
      }
      return jsonOk(_collabMosaicToJson(mosaic));
    } catch (e) {
      return _collabError(
        code: 'mosaic_status_failed',
        message: 'Failed to refresh mosaic status',
        error: e,
      );
    }
  }

  /// POST `/api/mosaic/projects/<projectId>/output` — download the FINISHED
  /// mosaic the owner assembled + republished to the swarm, persist it as this
  /// project's output master, and mark it complete (the participant end of the
  /// "publish the finished mosaic to every participant" loop). The destination
  /// is fixed under the project's assembly dir: the seam deliberately exposes no
  /// caller-supplied output path, so an untrusted remote cannot steer the
  /// hub-served bytes to an arbitrary location on the appliance host.
  Future<Response> handleDownloadCollaborativeOutput(
    Request request,
    String projectId,
  ) async {
    _logInfo('[API] POST /api/mosaic/projects/$projectId/output');
    final id = int.tryParse(projectId);
    if (id == null) {
      return jsonError(
        code: 'invalid_project_id',
        message: 'projectId must be an integer',
        statusCode: 400,
      );
    }
    try {
      final path = await _collab.downloadOutput(id);
      return jsonOk({'projectId': id, 'outputPath': path});
    } catch (e) {
      return _collabError(
        code: 'mosaic_output_download_failed',
        message: 'Failed to download mosaic output',
        error: e,
      );
    }
  }

  /// The durable project workflow these routes serve: this process's own,
  /// since the routes run on the imaging host.
  MosaicProjectWorkflow get _projects =>
      container.read(mosaicProjectWorkflowProvider);

  MosaicProjectService get _projectService =>
      container.read(mosaicProjectServiceProvider);

  /// GET `/api/mosaic/projects` — every durable project, newest first.
  Future<Response> handleListProjects(Request request) async {
    final projects = await _projects.listProjects();
    return jsonOk({
      'projects': [for (final p in projects) MosaicProjectWire.project(p)],
    });
  }

  /// POST `/api/mosaic/projects` — persist a design as a durable project.
  Future<Response> handleCreateProject(Request request) async {
    final design = MosaicProjectWire.designFrom(
      requireObject(await readJsonObject(request), 'design'),
    );
    _logInfo('[API] POST /api/mosaic/projects "${design.name}"');
    final projectId = await _projects.createProject(design);
    return jsonOk({'projectId': projectId});
  }

  /// GET `/api/mosaic/projects/<projectId>` — the project, its panels and
  /// masters; 404 when there is no such project.
  Future<Response> handleGetProject(Request request, String projectId) async {
    final id = requirePathInt(projectId, 'projectId', positive: true);
    final snapshot = await _projects.load(id);
    if (snapshot.project == null) return _projectNotFound(id);
    return jsonOk(MosaicProjectWire.snapshot(snapshot));
  }

  /// GET `/api/mosaic/projects/<projectId>/capture` — the per-panel capture
  /// targets a client builds the mosaic sequence from.
  Future<Response> handleCaptureRequest(
    Request request,
    String projectId,
  ) async {
    final id = requirePathInt(projectId, 'projectId', positive: true);
    final capture = await _captureRequest(id);
    return jsonOk(MosaicProjectWire.captureRequest(capture));
  }

  /// POST `/api/mosaic/projects/<projectId>/capture` — the client's mosaic
  /// sequence started; the project and its open panels are capturing.
  Future<Response> handleMarkCapturing(
    Request request,
    String projectId,
  ) async {
    final id = requirePathInt(projectId, 'projectId', positive: true);
    final capture = await _captureRequest(id);
    await _projectService.markCapturing(id, capture.panels);
    return jsonOk({'projectId': id});
  }

  /// POST `/api/mosaic/projects/<projectId>/integrate` — a job that integrates
  /// every panel; its result is `{outcomes: [...]}`.
  Future<Response> handleIntegrateProject(
    Request request,
    String projectId,
  ) async {
    final id = requirePathInt(projectId, 'projectId', positive: true);
    final body = await readJsonObject(request);
    final settingsJson = body['settings'];
    final settings = settingsJson == null
        ? IntegrationSettings.defaults
        : IntegrationSettings.fromJson(requireObject(body, 'settings'));
    return _startProjectJob(JobOperation.mosaicIntegrate, () async {
      final outcomes = await _projects.integratePanels(id, settings: settings);
      return {
        'outcomes': [for (final o in outcomes) MosaicProjectWire.outcome(o)],
      };
    });
  }

  /// POST `/api/mosaic/projects/<projectId>/stitch` — a job that stitches
  /// the panel masters into the project's mosaic master.
  Future<Response> handleStitchProject(
    Request request,
    String projectId,
  ) async {
    final id = requirePathInt(projectId, 'projectId', positive: true);
    return _startProjectJob(JobOperation.mosaicStitch, () async {
      await _projects.stitchProject(id);
      return {'projectId': id};
    });
  }

  /// GET `/api/mosaic/projects/<projectId>/masters/<masterId>/preview` — the
  /// preview PNG of one of the project's masters (a panel's or the stitched
  /// mosaic).
  Future<Response> handleMasterPreview(
    Request request,
    String projectId,
    String masterId,
  ) async {
    final id = requirePathInt(projectId, 'projectId', positive: true);
    final master = requirePathInt(masterId, 'masterId', positive: true);
    final snapshot = await _projects.load(id);
    if (snapshot.project == null) return _projectNotFound(id);
    final owned =
        snapshot.panelMasters[master] ??
        (snapshot.stitchedMaster?.id == master
            ? snapshot.stitchedMaster
            : null);
    final preview = owned?.previewPngPath;
    final file = preview == null ? null : File(preview);
    final stat = await file?.stat();
    if (file == null ||
        stat == null ||
        stat.type != FileSystemEntityType.file ||
        stat.size <= 0) {
      return jsonError(
        code: 'mosaic_preview_not_found',
        message: 'Mosaic project $id has no preview for master $master.',
        statusCode: 404,
      );
    }
    return streamResponse(
      file.openRead(),
      contentType: 'image/png',
      contentLength: stat.size,
      headers: {HttpHeaders.cacheControlHeader: 'private, max-age=60'},
    );
  }

  /// The capture targets of project [id]: 404 when there is no such
  /// project, 409 when it has no panels or two panels share a target.
  Future<MosaicCaptureRequest> _captureRequest(int id) async {
    try {
      return await _projectService.captureRequest(id);
    } on ArgumentError catch (e, stackTrace) {
      throw HandlerFailure(
        code: 'mosaic_project_not_found',
        message: 'No mosaic project with id $id.',
        statusCode: 404,
        cause: e,
        stackTrace: stackTrace,
      );
    } on StateError catch (e, stackTrace) {
      throw HandlerFailure(
        code: 'mosaic_capture_not_ready',
        message: e.message,
        statusCode: 409,
        cause: e,
        stackTrace: stackTrace,
      );
    }
  }

  Response _projectNotFound(int id) => jsonError(
    code: 'mosaic_project_not_found',
    message: 'No mosaic project with id $id.',
    statusCode: 404,
  );

  Response _startProjectJob(
    JobOperation operation,
    Future<Map<String, Object?>> Function() work,
  ) {
    final job = jobManager.start(
      operation: operation,
      deviceId: null,
      work: (sink, cancellation) async {
        sink.update(null, operation.wire);
        // The work has no cancellation hook: it runs to its end, and the job
        // manager honors a cancellation asked for meanwhile.
        return work();
      },
    );
    return jsonOk({
      'jobId': job.jobId,
      'status': job.state.wireName,
      'operation': job.operation,
    });
  }

  Map<String, dynamic> _collabMosaicToJson(CollabMosaic m) => {
    'mosaicId': m.mosaicId,
    if (m.ownerAccountId.isNotEmpty) 'ownerAccountId': m.ownerAccountId,
    if (m.ownerDisplayName != null) 'ownerDisplayName': m.ownerDisplayName,
    'name': m.name,
    'rows': m.rows,
    'cols': m.cols,
    'overlapPct': m.overlapPct,
    'positionAngleDeg': m.positionAngleDeg,
    'centerRaDeg': m.centerRaDeg,
    'centerDecDeg': m.centerDecDeg,
    'status': m.status.wire,
    'outputPresent': m.outputPresent,
    'panels': m.panels.map(_collabPanelToJson).toList(),
  };

  Map<String, dynamic> _collabPanelToJson(CollabMosaicPanel p) => {
    'panelIndex': p.panelIndex,
    'centerRaDeg': p.centerRaDeg,
    'centerDecDeg': p.centerDecDeg,
    'status': p.status,
    if (p.assignedAccountId != null) 'assignedAccountId': p.assignedAccountId,
    if (p.assignedRigId != null) 'assignedRigId': p.assignedRigId,
    if (p.assignedDisplayName != null)
      'assignedDisplayName': p.assignedDisplayName,
    'uploaded': p.uploaded,
  };

  MosaicConfig _parseMosaicConfig(Map<String, dynamic> json) {
    return MosaicConfig(
      // Bound the centre here, at the one place every mosaic endpoint parses
      // config. POST /api/mosaic/validate already reports an out-of-range RA,
      // but calculate-area / generate-panels / estimate-time /
      // generate-sequence accepted it and silently WRAPPED it modulo 24 — a
      // centre of 83.822 (degrees mistaken for hours) produced panels at
      // 11.79h and a fully runnable sequence aimed at the wrong sky. Reject it
      // instead of planning a night against bogus coordinates.
      centerRa: requireDouble(json, 'centerRa', min: 0, max: 24),
      centerDec: requireDouble(json, 'centerDec', min: -90, max: 90),
      // A panel is a physical field of view: zero or negative produced a
      // "successful" plan with areaSquareDegrees: -2.67.
      panelWidthArcmin: requireDouble(json, 'panelWidthArcmin', min: 0.001),
      panelHeightArcmin: requireDouble(json, 'panelHeightArcmin', min: 0.001),
      // Overlap is a fraction of a panel, so it must stay under 100%: at
      // exactly 100 the inter-panel step is zero and every panel in the grid
      // collapsed onto the SAME centre (a 2x2 imaging one spot four times);
      // above 100 the step goes negative and the grid came out mirrored.
      overlapPercent:
          optionalDouble(json, 'overlapPercent', min: 0, max: 99) ?? 10.0,
      rotation: optionalDouble(json, 'rotation', min: -360, max: 360) ?? 0.0,
      panelsHorizontal: requireInt(json, 'panelsHorizontal', min: 1),
      panelsVertical: requireInt(json, 'panelsVertical', min: 1),
      startCorner: _parseStartCorner(optionalString(json, 'startCorner')),
      serpentine: optionalBool(json, 'serpentine') ?? true,
    );
  }

  MosaicStartCorner _parseStartCorner(String? name) {
    if (name == null) return MosaicStartCorner.topLeft;
    for (final corner in MosaicStartCorner.values) {
      if (corner.name == name) return corner;
    }
    throw BadRequestError(
      field: 'startCorner',
      expected: MosaicStartCorner.values.map((c) => c.name).join(' | '),
    );
  }

  MosaicExposureSettings _parseExposureSettings(Map<String, dynamic> json) {
    return MosaicExposureSettings(
      // An exposure is a duration. Unbounded, this emitted a runnable
      // ExposureNode with durationSecs: -300 (and estimatedTimeSecs: -540)
      // straight to the camera driver.
      exposureSeconds: requireDouble(json, 'exposureSeconds', min: 0.000001),
      exposuresPerPanel: requireInt(json, 'exposuresPerPanel', min: 1),
      filterName: optionalString(json, 'filterName'),
      binning: optionalInt(json, 'binning', min: 1, max: 16),
      gain: optionalDouble(json, 'gain', min: 0),
      offset: optionalDouble(json, 'offset', min: 0),
    );
  }

  MosaicSequenceOptions _parseSequenceOptions(Map<String, dynamic> json) {
    return MosaicSequenceOptions(
      autofocusPerPanel: optionalBool(json, 'autofocusPerPanel') ?? false,
      autofocusInterval: optionalInt(json, 'autofocusInterval') ?? 0,
      centerAfterSlew: optionalBool(json, 'centerAfterSlew') ?? false,
      ditherBetweenExposures:
          optionalBool(json, 'ditherBetweenExposures') ?? false,
      ditherPixels: optionalDouble(json, 'ditherPixels'),
      minAltitude: optionalDouble(json, 'minAltitude'),
      maxAltitude: optionalDouble(json, 'maxAltitude'),
    );
  }

  Map<String, dynamic> _panelToJson(MosaicPanel panel) {
    return {
      'raHours': panel.raHours,
      'decDegrees': panel.decDegrees,
      'panelIndex': panel.index,
      'name': panel.name,
      'row': panel.row,
      'col': panel.col,
    };
  }

  Map<String, dynamic> _nodeToJson(SequenceNode node) {
    final base = {
      'id': node.id,
      'name': node.name,
      'type': node.runtimeType.toString(),
      'parentId': node.parentId,
      'orderIndex': node.orderIndex,
      'isEnabled': node.isEnabled,
    };

    if (node is ExposureNode) {
      base['durationSecs'] = node.durationSecs;
      base['count'] = node.count;
      base['filter'] = node.filter;
      base['frameType'] = node.frameType.name;
    } else if (node is InstructionSetNode) {
      base['childIds'] = node.childIds;
    } else if (node is TargetHeaderNode) {
      base['targetName'] = node.targetName;
      base['raHours'] = node.raHours;
      base['decDegrees'] = node.decDegrees;
      base['childIds'] = node.childIds;
    } else if (node is LoopNode) {
      base['repeatCount'] = node.repeatCount;
      base['childIds'] = node.childIds;
    } else if (node is SlewNode) {
      base['customRa'] = node.customRa;
      base['customDec'] = node.customDec;
    }

    return base;
  }
}
