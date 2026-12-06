// Center-column and right-panel view models.
part of '../night_control_contracts.dart';

/// One thumbnail in the frame strip.
class StripFrameVm extends Equatable {
  const StripFrameVm({
    required this.id,
    required this.capturedAt,
    required this.isNewest,
    this.frameNumber,
    this.filter,
    this.exposureSecs,
    this.hfr,
    this.starCount,
    this.accepted,
    this.exclusion,
    this.thumbnailPath,
    this.filePath,
    this.hostPath,
  });

  /// The captured_images row id.
  final int id;

  /// The run's frame number ("#43"), when the file name or row carries it.
  final int? frameNumber;

  final DateTime capturedAt;
  final String? filter;
  final double? exposureSecs;
  final double? hfr;
  final int? starCount;

  /// True accepted, false rejected (dimmed, error-tone HFR), null when the
  /// frame was never graded.
  final bool? accepted;

  /// Why the run's frame watch took the frame out of the accepted set (off
  /// target, obstructed), or null.
  final FrameExclusionKind? exclusion;

  /// The thumbnail sidecar, when one was written.
  final String? thumbnailPath;

  /// The FITS file; null on a remote viewer without the file.
  final String? filePath;

  /// Where the imaging host saved the FITS file, on a remote viewer too: the
  /// frame on the main image names the same path, which is how its pill
  /// finds its frame number and verdict.
  final String? hostPath;

  /// Ringed in the strip.
  final bool isNewest;

  @override
  List<Object?> get props => <Object?>[
        id,
        frameNumber,
        capturedAt,
        filter,
        exposureSecs,
        hfr,
        starCount,
        accepted,
        exclusion,
        thumbnailPath,
        filePath,
        hostPath,
        isNewest,
      ];
}

enum SeriesMarkerKind { autofocus, dither, flip, reject }

/// A vertical event line on a session chart.
class SeriesMarker extends Equatable {
  const SeriesMarker(this.t, this.kind);

  final DateTime t;
  final SeriesMarkerKind kind;

  @override
  List<Object?> get props => <Object?>[
        t,
        kind,
      ];
}

/// Which quantity a series line is. The unit is fixed by the id, so the guide
/// lines are always pixels until PHD2's pixel scale is exposed (plan N4).
enum NightSeriesId {
  /// HFR in pixels.
  hfr,

  /// Detected stars, a count.
  stars,

  /// Guide error in pixels.
  guideRa,
  guideDec,

  /// Degrees Celsius.
  sensorTemp,
  focuserTemp,
  ambientTemp,

  /// Focuser steps.
  focuserPosition,
}

/// One line of a session chart.
class SeriesLineVm extends Equatable {
  const SeriesLineVm({
    required this.id,
    required this.points,
    required this.tone,
    this.secondaryAxis = false,
    this.dashed = false,
    this.stepped = false,
  });

  final NightSeriesId id;

  /// Time ordered. Null-y points are gaps.
  final List<SeriesPoint> points;

  final SeriesChartTone tone;

  /// Drawn against the right axis (stars against HFR, focuser steps against
  /// temperature).
  final bool secondaryAxis;
  final bool dashed;

  /// Holds each value until the next one (focuser position).
  final bool stepped;

  @override
  List<Object?> get props => <Object?>[
        id,
        points,
        tone,
        secondaryAxis,
        dashed,
        stepped,
      ];
}

/// One of the three session charts (HFR · stars, guiding, temperature ·
/// focus) with its legend values.
class NightSeriesVm extends Equatable {
  const NightSeriesVm({
    required this.lines,
    this.markers = const <SeriesMarker>[],
    this.from,
    this.to,
    this.legend = const <MetricVm>[],
    this.sampleCount,
  });

  /// At most three.
  final List<SeriesLineVm> lines;
  final List<SeriesMarker> markers;

  /// The x range; null fits the data.
  final DateTime? from;
  final DateTime? to;

  /// Values under the chart ("HFR 2.13 (min 1.98)", "RA 0.31″", "SNR 42").
  final List<MetricVm> legend;

  /// "session, 87 frames": the frame count behind the chart, when per frame.
  final int? sampleCount;

  bool get isEmpty => lines.every((l) => l.points.isEmpty);

  @override
  List<Object?> get props => <Object?>[
        lines,
        markers,
        from,
        to,
        legend,
        sampleCount,
      ];
}

/// One cell of a metric grid ("2.13 / HFR −0.04").
class MetricVm extends Equatable {
  const MetricVm({
    required this.label,
    this.value,
    this.delta,
    this.deltaTone = MetricGridTone.neutral,
    this.valueTone = MetricGridTone.neutral,
  });

  final NightText label;

  /// Formatted with its unit ("3.4″", "639 GB"). Null renders a dash.
  final String? value;

  /// Signed and formatted ("−0.04"); null when there is nothing to compare.
  final String? delta;
  final MetricGridTone deltaTone;
  final MetricGridTone valueTone;

  @override
  List<Object?> get props => <Object?>[
        label,
        value,
        delta,
        deltaTone,
        valueTone,
      ];
}

/// Overview's "Last frame · #43" block.
class NightLastFrameVm extends Equatable {
  const NightLastFrameVm({
    required this.metrics,
    this.frameNumber,
    this.histogram,
    this.accepted,
    this.rejectReason,
  });

  final int? frameNumber;

  /// The run's verdict on the frame; null when the run did not grade it.
  final bool? accepted;

  /// Why the run rejected the frame, in its own words.
  final String? rejectReason;

  /// HFR, FWHM, Ecc, Stars, Median, Bg σ, SNR, Solve, each with its delta
  /// against the night median when the night has that metric.
  final List<MetricVm> metrics;

  /// 256 bins; null hides the histogram.
  final List<int>? histogram;

  @override
  List<Object?> get props => <Object?>[
        frameNumber,
        accepted,
        rejectReason,
        metrics,
        histogram,
      ];
}

/// Overview's "Session · 87 frames · 4 h 21 m" block.
class NightSessionVm extends Equatable {
  const NightSessionVm({
    required this.metrics,
    this.frameCount,
    this.elapsed,
    this.rejectStreak,
  });

  final int? frameCount;
  final Duration? elapsed;

  /// Accepted, Rejected, Integration, Remaining, Autofocus, Dithers, Disk,
  /// Dropouts; a metric with no source is left out.
  final List<MetricVm> metrics;

  /// The frames the run's grader is rejecting one after another, and why;
  /// null while it is not.
  final NightText? rejectStreak;

  @override
  List<Object?> get props => <Object?>[
        frameCount,
        elapsed,
        metrics,
        rejectStreak,
      ];
}

enum EquipmentKind { camera, filterWheel, focuser, mount, guider, rotator }

/// The dot before an equipment row.
enum EquipmentStatus {
  /// Connected and doing what the run needs.
  ok,

  /// Connected but needs a look (guider not looping).
  attention,

  /// Errored or dropped.
  fault,

  /// Not configured in the profile, or not connected.
  absent,
}

/// One Equipment row ("Camera  −10.0 °C · 20% · g139 o21 · 1×1").
class EquipmentRowVm extends Equatable {
  const EquipmentRowVm({
    required this.kind,
    required this.status,
    this.deviceName,
    this.details = const <NightText>[],
  });

  final EquipmentKind kind;
  final EquipmentStatus status;
  final String? deviceName;

  /// Joined with " · ". Empty with [EquipmentStatus.absent] renders "none".
  final List<NightText> details;

  @override
  List<Object?> get props => <Object?>[
        kind,
        status,
        deviceName,
        details,
      ];
}

/// Where the Conditions block gets its numbers.
enum ConditionsSource {
  /// An ObservingConditions device.
  device,

  /// Internet weather only: a nearby station's report or a model, not a
  /// reading at the site.
  internet,

  /// Nothing; the header reads "no weather source".
  none,
}

/// Overview's Conditions block.
class NightConditionsVm extends Equatable {
  const NightConditionsVm({
    required this.source,
    this.safe,
    this.metrics = const <MetricVm>[],
    this.notes = const <NightText>[],
    this.skyOverride = NightSkyOverride.none,
    this.verdictUnknown = false,
    this.noData = false,
  });

  final ConditionsSource source;

  /// The verdict cannot be known (the imaging host is out of reach); shown
  /// as unknown rather than read as safe or unsafe.
  final bool verdictUnknown;

  /// Monitoring is on but no weather source reports; shown as "no data"
  /// rather than as safe.
  final bool noData;

  /// The weather-safety verdict; null when no evaluator has one.
  final bool? safe;

  /// Seeing and SQM appear only when a device reports them.
  final List<MetricVm> metrics;

  /// What decides the verdict and what the run's own frames say, one line
  /// each.
  final List<NightText> notes;

  /// Whether the operator's "the sky is clear" override is offered or in
  /// force.
  final NightSkyOverride skyOverride;

  @override
  List<Object?> get props => <Object?>[
        source,
        verdictUnknown,
        noData,
        safe,
        metrics,
        notes,
        skyOverride,
      ];
}

/// The operator's "the sky is clear" override on the Conditions block.
enum NightSkyOverride {
  /// Nothing to set aside.
  none,

  /// The weather verdict holds or warns and may be set aside.
  offer,

  /// The verdict is set aside; the override can be ended.
  active,
}

/// One Log line ("23:49  #43 Ha accepted · HFR 2.13").
class NightLogEntryVm extends Equatable {
  const NightLogEntryVm({
    required this.at,
    required this.message,
    this.tone = MetricGridTone.neutral,
  });

  final DateTime at;
  final NightText message;

  /// [MetricGridTone.bad] for a rejection, [MetricGridTone.warning] for a lost star.
  final MetricGridTone tone;

  @override
  List<Object?> get props => <Object?>[
        at,
        message,
        tone,
      ];
}

/// The rows of "Before you start". The widget maps an id to its in-place
/// action (the guider's Loop) when [ChecklistItemVm.destination] is null.
enum ChecklistItemId {
  camera,
  filterWheel,
  focuser,
  mount,
  guider,
  solver,
  disk,
  weather,
  dawn,
  site,

  /// This phone cannot post notifications: nothing would say the run stopped.
  alerts,
}

enum ChecklistItemState {
  /// Ready ("✓").
  ok,

  /// Will work but needs a look ("!").
  attention,

  /// Stops the run from starting.
  blocked,
}

/// One row of "Before you start".
class ChecklistItemVm extends Equatable {
  const ChecklistItemVm({
    required this.id,
    required this.state,
    required this.title,
    this.detail,
    this.actionLabel,
    this.destination,
    this.connectsProfile = false,
  });

  final ChecklistItemId id;
  final ChecklistItemState state;
  final NightText title;

  /// "connected · not looping". The dawn row states the configured
  /// safety policy exactly, including "off" and "no site".
  final NightText? detail;

  /// "Loop", "Add"; null shows no action.
  final NightText? actionLabel;

  /// Where the action goes, when it is a navigation.
  final Destination? destination;

  /// The action connects the active profile's devices in place, as Connect
  /// all does, instead of going somewhere.
  final bool connectsProfile;

  @override
  List<Object?> get props => <Object?>[
        id,
        state,
        title,
        detail,
        actionLabel,
        destination,
        connectsProfile,
      ];
}
