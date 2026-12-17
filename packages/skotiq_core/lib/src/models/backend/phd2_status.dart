// Guider status types.
import 'package:skotiq_remote_protocol/codec.dart';

/// One reference star the built-in multi-star guider tracks (up to 8), as
/// the guider status carries it.
class GuideStar {
  /// Stable 0-based index/identity within the tracked-star list.
  final int id;

  /// Centroid X in guide-camera pixels.
  final double x;

  /// Centroid Y in guide-camera pixels.
  final double y;

  /// Integrated flux (star mass / brightness indicator).
  final double flux;

  /// Signal-to-noise ratio.
  final double snr;

  /// Whether this is the active lock star (the centroid corrections key off).
  final bool isLock;

  /// Per-star residual magnitude in pixels on the most recent matched frame,
  /// or `null` before the star has been matched at least once.
  final double? residual;

  /// Relative weight this star carries in the sigma-clipped weighted centroid
  /// (flux/SNR derived). Higher = a brighter, cleaner star that pulls the
  /// aggregate guide offset harder. 0.0 when the native guider did not supply it.
  final double weight;

  const GuideStar({
    required this.id,
    required this.x,
    required this.y,
    this.flux = 0.0,
    this.snr = 0.0,
    this.isLock = false,
    this.residual,
    this.weight = 0.0,
  });

  /// One star of a host's guider status ([toJson]).
  factory GuideStar.fromJson(Map<String, dynamic> json) {
    const row = 'tracked guide star';
    return GuideStar(
      id: requiredInt(json, 'id', row, min: 0),
      x: requiredDouble(json, 'x', row),
      y: requiredDouble(json, 'y', row),
      flux: requiredDouble(json, 'flux', row),
      snr: requiredDouble(json, 'snr', row),
      isLock: requiredBool(json, 'is_lock', row),
      residual: optionalDouble(json, 'residual', row),
      weight: requiredDouble(json, 'weight', row),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'x': x,
    'y': y,
    'flux': flux,
    'snr': snr,
    'is_lock': isLock,
    'residual': residual,
    'weight': weight,
  };

  @override
  bool operator ==(Object other) =>
      other is GuideStar &&
      other.id == id &&
      other.x == x &&
      other.y == y &&
      other.flux == flux &&
      other.snr == snr &&
      other.isLock == isLock &&
      other.residual == residual &&
      other.weight == weight;

  @override
  int get hashCode =>
      Object.hash(id, x, y, flux, snr, isLock, residual, weight);
}

/// Why the guider is stopped or held, as the guider status names it
/// (`GuidingStopReason` in the native sequencer, whose wire names and
/// sentences these are).
enum GuidingStopReason {
  autofocus('autofocus', 'Guiding paused for autofocus'),
  meridianFlip('meridian_flip', 'Guiding paused for the meridian flip'),
  trackingLimitHold(
    'tracking_limit_hold',
    'Guiding paused: the mount is at its tracking limit and waits for the flip',
  ),
  mountMove('mount_move', 'Guiding paused while the mount moves'),
  preMeridianHold(
    'pre_meridian_hold',
    'Guiding paused: the run waits at the meridian for the flip',
  ),
  sequenceStep(
    'sequence_step',
    "Guiding stopped by the sequence's Stop Guiding step",
  ),
  ditherSettle('dither_settle', 'Guiding is settling after a dither'),
  runStopped('run_stopped', 'Guiding stopped because the run was stopped'),
  runFailed('run_failed', 'Guiding stopped because the run failed'),
  operator('operator', 'Guiding stopped from the guider controls'),
  mountFault('mount_fault', 'Guiding stopped: the mount moved on its own');

  const GuidingStopReason(this.wire, this.text);

  /// The snake_case name on the wire and in the REST API.
  final String wire;

  /// Plain words for a status line.
  final String text;

  /// The reason [wire] names, or null for one this build does not know.
  static GuidingStopReason? fromWire(String? wire) {
    for (final reason in values) {
      if (reason.wire == wire) return reason;
    }
    return null;
  }
}

/// Plain words for a guider stop reason (see [Phd2Status.stopReason]), or
/// null for none. An unknown reason is shown as given rather than hidden.
String? guidingStopReasonText(String? reason) {
  if (reason == null || reason.isEmpty) return null;
  return GuidingStopReason.fromWire(reason)?.text ??
      'Guiding stopped ($reason)';
}

/// What the host's guider (PHD2 or the built-in multi-star guider) is doing.
class Phd2Status {
  /// The guider that answered: `phd2_guider` or the built-in guider's id.
  /// Null when no guider answered (no host, no native library).
  final String? deviceId;

  /// Current guider state (Stopped, Guiding, Calibrating, etc.)
  final String state;

  final bool connected;

  /// Root mean square distance of the guide star from its lock position,
  /// guide-camera pixels, per axis and total. [pixelScale] turns it into
  /// arcseconds.
  final double rmsRa;
  final double rmsDec;
  final double rmsTotal;

  /// Signal-to-noise ratio of guide star
  final double snr;

  /// Mass of the guide star (brightness indicator)
  final double starMass;

  /// Average guide star distance from lock position (pixels)
  final double avgDistance;

  /// Guide camera pixel scale in arcseconds per pixel, from PHD2's profile
  /// (or the built-in guider's camera and binning). Null when the guider has
  /// no scale to give, so guide errors stay in pixels.
  final double? pixelScale;

  /// Per-star tracked-star list. Populated by the built-in multi-star guider
  /// (up to 8 stars); empty for PHD2, which reports only the single
  /// aggregate lock star above.
  final List<GuideStar> trackedStars;

  /// Why the guider is stopped or held, as the native layer names it
  /// (`autofocus`, `meridian_flip`, `tracking_limit_hold`, `mount_move`,
  /// `pre_meridian_hold`, `sequence_step`, `dither_settle`, `run_stopped`,
  /// `operator`). Null while guiding runs or when nothing recorded a reason.
  /// A planned stop is not lost guiding; see [guidingStopReasonText].
  final String? stopReason;

  const Phd2Status({
    this.deviceId,
    required this.state,
    required this.connected,
    this.rmsRa = 0.0,
    this.rmsDec = 0.0,
    this.rmsTotal = 0.0,
    this.snr = 0.0,
    this.starMass = 0.0,
    this.avgDistance = 0.0,
    this.pixelScale,
    this.trackedStars = const [],
    this.stopReason,
  });

  /// A host's `GET /api/guider/status` body ([toJson]).
  factory Phd2Status.fromJson(Map<String, dynamic> json) {
    const row = 'guider status';
    return Phd2Status(
      deviceId: optionalString(json, 'deviceId', row, allowEmpty: true),
      state: requiredString(json, 'state', row, allowEmpty: true),
      connected: requiredBool(json, 'connected', row),
      rmsRa: requiredDouble(json, 'rmsRa', row),
      rmsDec: requiredDouble(json, 'rmsDec', row),
      rmsTotal: requiredDouble(json, 'rmsTotal', row),
      snr: requiredDouble(json, 'snr', row),
      starMass: requiredDouble(json, 'starMass', row),
      avgDistance: requiredDouble(json, 'avgDistance', row),
      pixelScale: _positiveOrNull(json['pixelScale']),
      trackedStars: _trackedStars(json['trackedStars'], row),
      stopReason: optionalString(json, 'stopReason', row, allowEmpty: true),
    );
  }

  /// PHD2 and external guiders report one lock star and send no list.
  static List<GuideStar> _trackedStars(Object? raw, String row) {
    if (raw == null) return const [];
    if (raw is! List) {
      throw FormatException('$row.trackedStars must be a list');
    }
    return [
      for (final star in raw)
        if (star is Map)
          GuideStar.fromJson(Map<String, dynamic>.from(star))
        else
          throw FormatException('$row.trackedStars holds a non-object star'),
    ];
  }

  /// [rmsRa], [rmsDec] and [rmsTotal] in arcseconds; null without a
  /// [pixelScale], never a guess.
  double? get rmsRaArcsec => _arcsec(rmsRa);
  double? get rmsDecArcsec => _arcsec(rmsDec);
  double? get rmsTotalArcsec => _arcsec(rmsTotal);

  double? _arcsec(double pixels) {
    final scale = pixelScale;
    return scale == null ? null : pixels * scale;
  }

  /// The wire body. `rmsRa`, `rmsDec` and `rmsTotal` keep their pixels for
  /// clients that read them; `rmsUnit` names that unit, and the `...Arcsec`
  /// fields carry the same RMS in arcseconds.
  Map<String, dynamic> toJson() => {
    'deviceId': deviceId,
    'state': state,
    'connected': connected,
    'rmsRa': rmsRa,
    'rmsDec': rmsDec,
    'rmsTotal': rmsTotal,
    'rmsUnit': 'guidePixels',
    'rmsRaArcsec': rmsRaArcsec,
    'rmsDecArcsec': rmsDecArcsec,
    'rmsTotalArcsec': rmsTotalArcsec,
    'snr': snr,
    'starMass': starMass,
    'avgDistance': avgDistance,
    'pixelScale': pixelScale,
    'trackedStars': trackedStars.map((s) => s.toJson()).toList(),
    'stopReason': stopReason,
  };

  bool get isGuiding => state == 'Guiding';

  bool get isCalibrating => state == 'Calibrating';

  bool get isStopped => state == 'Stopped';

  static double? _positiveOrNull(Object? value) {
    if (value is! num) return null;
    final scale = value.toDouble();
    return scale.isFinite && scale > 0 ? scale : null;
  }
}
