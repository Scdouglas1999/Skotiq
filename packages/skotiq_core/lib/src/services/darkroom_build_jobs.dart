import 'darkroom_autopilot/darkroom_replies.dart' show DarkroomFilterBuild;
import 'darkroom_build_service.dart';

/// Where a master build is.
enum DarkroomJobStage {
  /// Registering every light from its stars to find the common crop.
  framing,

  /// The pre-pass is done and the build waits for the crop to be accepted.
  awaitingReview,
  building,
  exporting,
  done,
  failed,
  stopped,
}

/// A master build running in the background, independent of any screen.
class DarkroomBuildJob {
  const DarkroomBuildJob({
    required this.target,
    required this.stage,
    required this.message,
    required this.startedAt,
    this.unattended = false,
    this.nightRunId,
    this.finishedAt,
    this.plan,
    this.preview,
    this.directory,
    this.filter,
    this.filterIndex = 0,
    this.filterCount = 0,
    this.framesDone = 0,
    this.framesTotal = 0,
    this.overallDone = 0,
    this.overallTotal = 0,
    this.eta,
    this.currentImageId,
    this.filterResults = const [],
    this.report,
    this.error,
    this.warnings = const [],
  });

  final String target;
  final DarkroomJobStage stage;
  final String message;
  final DateTime startedAt;
  final bool unattended;

  /// The night-end run that started this build, when it was one. A build of
  /// that run that waits for the framing check is delivered and announced by
  /// the run once it is accepted and finishes.
  final String? nightRunId;

  /// When the build ended: done, failed or stopped.
  final DateTime? finishedAt;
  final DarkroomBuildPlan? plan;
  final DarkroomRegistrationPreview? preview;
  final String? directory;

  final String? filter;
  final int filterIndex;
  final int filterCount;

  /// Lights done and offered in the current step (pre-pass or filter).
  final int framesDone;
  final int framesTotal;

  /// Lights done and offered over the whole build.
  final int overallDone;
  final int overallTotal;
  final Duration? eta;

  /// The light being processed, for a thumbnail.
  final int? currentImageId;

  /// Finished filters: native results, or `{filter, error}`.
  final List<Map<String, dynamic>> filterResults;
  final Map<String, dynamic>? report;
  final String? error;
  final List<String> warnings;

  bool get active =>
      stage == DarkroomJobStage.framing ||
      stage == DarkroomJobStage.building ||
      stage == DarkroomJobStage.exporting;

  DarkroomBuildJob copyWith({
    DarkroomJobStage? stage,
    String? message,
    DarkroomBuildPlan? plan,
    DarkroomRegistrationPreview? preview,
    String? directory,
    String? filter,
    int? filterIndex,
    int? filterCount,
    int? framesDone,
    int? framesTotal,
    int? overallDone,
    int? overallTotal,
    Duration? eta,
    bool clearEta = false,
    int? currentImageId,
    List<Map<String, dynamic>>? filterResults,
    Map<String, dynamic>? report,
    String? error,
    bool clearError = false,
    List<String>? warnings,
    DateTime? finishedAt,
  }) => DarkroomBuildJob(
    target: target,
    unattended: unattended,
    nightRunId: nightRunId,
    startedAt: startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
    stage: stage ?? this.stage,
    message: message ?? this.message,
    plan: plan ?? this.plan,
    preview: preview ?? this.preview,
    directory: directory ?? this.directory,
    filter: filter ?? this.filter,
    filterIndex: filterIndex ?? this.filterIndex,
    filterCount: filterCount ?? this.filterCount,
    framesDone: framesDone ?? this.framesDone,
    framesTotal: framesTotal ?? this.framesTotal,
    overallDone: overallDone ?? this.overallDone,
    overallTotal: overallTotal ?? this.overallTotal,
    eta: clearEta ? null : (eta ?? this.eta),
    currentImageId: currentImageId ?? this.currentImageId,
    filterResults: filterResults ?? this.filterResults,
    report: report ?? this.report,
    error: clearError ? null : (error ?? this.error),
    warnings: warnings ?? this.warnings,
  );

  /// Whether the build ended, one way or another.
  bool get ended =>
      stage == DarkroomJobStage.done ||
      stage == DarkroomJobStage.failed ||
      stage == DarkroomJobStage.stopped;

  /// The job as it is saved across restarts. The report keeps what the
  /// summaries and delivery read; its per-frame lists stay in the build
  /// folder's `report.json`.
  Map<String, dynamic> toJson() => {
    'target': target,
    'stage': stage.name,
    'message': message,
    'startedAt': startedAt.toUtc().toIso8601String(),
    if (finishedAt != null) 'finishedAt': finishedAt!.toUtc().toIso8601String(),
    'unattended': unattended,
    if (nightRunId != null) 'nightRunId': nightRunId,
    if (plan != null) 'plan': plan!.toJson(),
    if (preview != null) 'preview': preview!.toJson(),
    if (directory != null) 'directory': directory,
    'filterResults': [for (final r in filterResults) _brief(r)],
    if (report != null) 'report': _briefReport(report!),
    if (error != null) 'error': error,
    'warnings': warnings,
    'overallTotal': overallTotal,
  };

  factory DarkroomBuildJob.fromJson(Map<String, dynamic> json) {
    final plan = json['plan'] is Map
        ? DarkroomBuildPlan.fromJson(
            Map<String, dynamic>.from(json['plan'] as Map),
          )
        : null;
    final report = json['report'] is Map
        ? Map<String, dynamic>.from(json['report'] as Map)
        : null;
    if (report != null && plan != null) report['plan'] = plan.toJson();
    return DarkroomBuildJob(
      target: json['target'] as String,
      stage: DarkroomJobStage.values.byName(json['stage'] as String),
      message: json['message'] as String? ?? '',
      startedAt: DateTime.parse(json['startedAt'] as String).toLocal(),
      finishedAt: json['finishedAt'] == null
          ? null
          : DateTime.parse(json['finishedAt'] as String).toLocal(),
      unattended: json['unattended'] == true,
      nightRunId: json['nightRunId'] as String?,
      plan: plan,
      preview: json['preview'] is Map
          ? DarkroomRegistrationPreview.fromJson(
              Map<String, dynamic>.from(json['preview'] as Map),
            )
          : null,
      directory: json['directory'] as String?,
      filterResults: [
        for (final r in json['filterResults'] as List? ?? const [])
          Map<String, dynamic>.from(r as Map),
      ],
      report: report,
      error: json['error'] as String?,
      warnings: [for (final w in json['warnings'] as List? ?? const []) '$w'],
      overallTotal: (json['overallTotal'] as num?)?.toInt() ?? 0,
    );
  }

  static Map<String, dynamic> _brief(Map<String, dynamic> result) => {
    for (final key in [
      'filter',
      'error',
      'frameCount',
      'totalIntegrationSec',
      'masterPath',
      'coveragePath',
    ])
      if (result.containsKey(key)) key: result[key],
    if (DarkroomFilterBuild.fromJson(result).skippedCount case final n?)
      'skippedCount': n,
  };

  static Map<String, dynamic> _briefReport(Map<String, dynamic> report) => {
    'results': [
      for (final r in report['results'] as List? ?? const [])
        _brief(Map<String, dynamic>.from(r as Map)),
    ],
    'failures': report['failures'] ?? const [],
    'delivery': report['delivery'],
  };
}

/// What the Darkroom keeps across restarts: the current build, the builds
/// waiting at the framing check, and the latest finished ones.
const String darkroomBuildJobsStateKey = 'build_jobs.v1';

/// How many finished builds are kept for the Activity tab.
const int darkroomRecentBuildsKept = 20;

/// The light ids of [plan] that go into the build, by filter: the lights the
/// accepted framing [preview] includes, or every planned light when there is
/// no preview. Lights the crop leaves out are not counted as build progress.
Map<String, List<int>> darkroomBuildLightIds(
  DarkroomBuildPlan plan,
  DarkroomRegistrationPreview? preview,
) {
  final included = preview == null
      ? null
      : {for (final f in preview.included) f.path};
  final byFilter = <String, List<int>>{};
  for (final g in plan.groups) {
    for (final l in g.lights) {
      if (included != null && !included.contains(l.path)) continue;
      byFilter.putIfAbsent(g.filter, () => []).add(l.id);
    }
  }
  return byFilter;
}

/// The master builds a night-end run starts and waits on.
abstract interface class DarkroomBuildQueue {
  /// Read the saved builds back.
  Future<void> restore();

  /// Every build that ends (done, failed or stopped), as it ends.
  Stream<DarkroomBuildJob> get finished;

  /// Completes once no build is running.
  Future<void> whenIdle();

  /// Build [target]'s masters with no framing check and no dialog.
  Future<DarkroomBuildJob> startUnattended(
    String target, {
    double minRetainedArea,
    bool announce,
    String? nightRunId,
    bool requireCalibration,
    Map<String, String> selectedFlats,
  });
}
