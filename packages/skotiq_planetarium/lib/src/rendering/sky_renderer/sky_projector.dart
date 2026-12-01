part of '../sky_renderer.dart';

/// Places sky coordinates on the sky canvas. The sky painter, the FOV
/// overlays, the measurement overlay, hit testing and the survey imagery all
/// project through it, so a footprint drawn on the sky lands on the stars it
/// covers.
///
/// Increasing RA runs to the left, points behind the projection plane are
/// culled, and [SkyViewMode.horizontal] rotates RA/Dec into alt/az with the
/// observer's latitude and sidereal time.
@immutable
class SkyProjector {
  /// The pose the sky is currently drawn at.
  final SkyViewState viewState;

  /// Screen position of the view center, i.e. `Offset(w / 2, h / 2)`.
  final Offset screenCenter;

  /// Screen pixels per degree of sky along the short canvas axis.
  final double pixelsPerDegree;

  /// Observer latitude in degrees. Only read in [SkyViewMode.horizontal].
  final double latitude;

  /// Local sidereal time in hours. Required — and only used — to project a
  /// fixed RA/Dec in [SkyViewMode.horizontal]. Null means "not supplied", in
  /// which case RA/Dec projection in that frame returns null rather than
  /// guessing (see [canProjectSkyCoordinates]).
  final double? lstHours;

  static const double _deg2rad = math.pi / 180;
  static const double _rad2deg = 180 / math.pi;

  const SkyProjector({
    required this.viewState,
    required this.screenCenter,
    required this.pixelsPerDegree,
    this.latitude = 0,
    this.lstHours,
  });

  /// Build a projector for a canvas of [size], using the same degrees→pixels
  /// mapping the sky painter uses (`min(w, h) / 2 / (fov / 2)`).
  factory SkyProjector.forSize(
    SkyViewState viewState,
    Size size, {
    double latitude = 0,
    double? lstHours,
  }) {
    return SkyProjector(
      viewState: viewState,
      screenCenter: Offset(size.width / 2, size.height / 2),
      pixelsPerDegree: scaleFor(size, viewState.fieldOfView),
      latitude: latitude,
      lstHours: lstHours,
    );
  }

  /// Degrees→pixels scale for a canvas of [size] showing [fieldOfViewDeg]
  /// across its short axis. Identical to the sky painter's own scale.
  static double scaleFor(Size size, double fieldOfViewDeg) =>
      math.min(size.width, size.height) / 2 / (fieldOfViewDeg / 2);

  /// Wrap a right-ascension difference into (-12, +12] hours.
  ///
  /// The 0h/24h seam is where naive overlays break: a target at RA 0.2h with
  /// the view at RA 23.9h has a raw difference of -23.7h (-355.5°), which a
  /// flat small-angle overlay scales into a box hundreds of screens away — so
  /// the FOV indicator simply vanishes for M31 and everything else near 0h.
  /// The spherical projection below is immune by construction (only the cosine
  /// and sine of the longitude difference enter it); this helper exists for
  /// callers that need the wrapped separation itself.
  static double normalizeRaDeltaHours(double deltaHours) {
    if (!deltaHours.isFinite) return deltaHours;
    var wrapped = deltaHours % 24;
    if (wrapped > 12) wrapped -= 24;
    if (wrapped <= -12) wrapped += 24;
    return wrapped;
  }

  /// Whether a fixed RA/Dec can be placed at all in the current view mode.
  ///
  /// The horizontal frame needs sidereal time to rotate RA/Dec into alt/az; if
  /// [lstHours] was not supplied, callers must draw nothing rather than fall
  /// back to the equatorial frame, which would put the box somewhere arbitrary.
  bool get canProjectSkyCoordinates =>
      viewState.viewMode != SkyViewMode.horizontal || lstHours != null;

  /// Project a celestial coordinate. Returns null when the point is behind the
  /// projection plane, when the pose is degenerate, or when the inputs are not
  /// finite — the caller must then draw nothing.
  Offset? project(CelestialCoordinate coord) =>
      projectRaDec(coord.ra, coord.dec);

  /// Project an RA (hours) / Dec (degrees) pair.
  Offset? projectRaDec(double raHours, double decDeg) {
    if (!raHours.isFinite || !decDeg.isFinite) return null;

    if (viewState.viewMode == SkyViewMode.horizontal) {
      final lst = lstHours;
      if (lst == null) return null;
      final (alt, az) = AstronomyCalculations.equatorialToHorizontal(
        raDeg: raHours * 15,
        decDeg: decDeg,
        latitudeDeg: latitude,
        lstHours: lst,
      );
      return projectAltAz(alt, az);
    }

    return _project(
      lonDeg: raHours * 15,
      latDeg: decDeg,
      centerLonDeg: viewState.centerRA * 15,
      centerLatDeg: viewState.centerDec,
    );
  }

  /// Project an alt/az pair in the horizontal frame. Azimuth is negated so East
  /// falls to the right of the screen, matching the sky painter.
  Offset? projectAltAz(double altDeg, double azDeg) {
    if (!altDeg.isFinite || !azDeg.isFinite) return null;
    return _project(
      lonDeg: -azDeg,
      latDeg: altDeg,
      centerLonDeg: -viewState.centerAz,
      centerLatDeg: viewState.centerAltitude,
    );
  }

  /// Screen-space angle (radians, clockwise from screen "up") of celestial
  /// north as seen at [coord].
  ///
  /// A sensor's position angle is measured from north, and north is only
  /// straight up at the view center — everywhere else the projection tilts it.
  /// Measured by finite difference through the real projection so it stays
  /// correct in every projection and view mode. Returns null when the point
  /// cannot be projected.
  double? northAngleAt(CelestialCoordinate coord) {
    const epsDeg = 0.01;
    // Step toward the pole we are not sitting on, so a target at +90° dec
    // still yields a usable tangent.
    final sign = coord.dec + epsDeg > 90 ? -1.0 : 1.0;
    final here = projectRaDec(coord.ra, coord.dec);
    final northward = projectRaDec(coord.ra, coord.dec + sign * epsDeg);
    if (here == null || northward == null) return null;
    final v = (northward - here) * sign;
    if (v.distance < 1e-9 || !v.dx.isFinite || !v.dy.isFinite) return null;
    return math.atan2(v.dx, -v.dy);
  }

  /// Inverse of [project]: turn a screen point back into a sky coordinate.
  ///
  /// Returns null when the point falls outside the projectable disc (possible
  /// for the orthographic and azimuthal-equidistant projections) or when the
  /// horizontal frame is active without a [lstHours].
  CelestialCoordinate? unproject(Offset point) {
    if (!point.dx.isFinite || !point.dy.isFinite) return null;

    if (viewState.viewMode == SkyViewMode.horizontal) {
      final lst = lstHours;
      if (lst == null) return null;
      final inverse = _inverse(
        point,
        centerLonDeg: -viewState.centerAz,
        centerLatDeg: viewState.centerAltitude,
      );
      if (inverse == null) return null;
      final (lonDeg, latDeg) = inverse;
      final (raDeg, decDeg) = AstronomyCalculations.horizontalToEquatorial(
        altDeg: latDeg,
        azDeg: -lonDeg,
        latitudeDeg: latitude,
        lstHours: lst,
      );
      return CelestialCoordinate(
        ra: _wrapRaHours(raDeg / 15),
        dec: decDeg.clamp(-90.0, 90.0),
      );
    }

    final inverse = _inverse(
      point,
      centerLonDeg: viewState.centerRA * 15,
      centerLatDeg: viewState.centerDec,
    );
    if (inverse == null) return null;
    final (lonDeg, latDeg) = inverse;
    return CelestialCoordinate(
      ra: _wrapRaHours(lonDeg / 15),
      dec: latDeg.clamp(-90.0, 90.0),
    );
  }

  static double _wrapRaHours(double hours) {
    if (!hours.isFinite) return 0;
    var wrapped = hours % 24;
    if (wrapped < 0) wrapped += 24;
    return wrapped;
  }

  Offset? _project({
    required double lonDeg,
    required double latDeg,
    required double centerLonDeg,
    required double centerLatDeg,
  }) => projectAround(
    projection: viewState.projection,
    rotationDeg: viewState.rotation,
    screenCenter: screenCenter,
    pixelsPerDegree: pixelsPerDegree,
    lonDeg: lonDeg,
    latDeg: latDeg,
    centerLonDeg: centerLonDeg,
    centerLatDeg: centerLatDeg,
  );

  /// The spherical projection both view modes share: a sphere point
  /// ([lonDeg], [latDeg]) around the center ([centerLonDeg], [centerLatDeg])
  /// through [projection], turned by [rotationDeg] and scaled about
  /// [screenCenter]. The equatorial frame passes RA/Dec, the horizontal frame
  /// negated azimuth and altitude. Null when the point is behind the
  /// projection plane or any input is not finite.
  static Offset? projectAround({
    required SkyProjection projection,
    required double rotationDeg,
    required Offset screenCenter,
    required double pixelsPerDegree,
    required double lonDeg,
    required double latDeg,
    required double centerLonDeg,
    required double centerLatDeg,
  }) {
    if (!pixelsPerDegree.isFinite || pixelsPerDegree <= 0) return null;
    if (!centerLonDeg.isFinite || !centerLatDeg.isFinite) return null;

    final lon1 = centerLonDeg * _deg2rad;
    final lat1 = centerLatDeg * _deg2rad;
    final lon2 = lonDeg * _deg2rad;
    final lat2 = latDeg * _deg2rad;

    final cosc =
        math.sin(lat1) * math.sin(lat2) +
        math.cos(lat1) * math.cos(lat2) * math.cos(lon2 - lon1);

    if (cosc.isNaN || cosc < 0.01) return null;

    double x;
    double y;

    switch (projection) {
      case SkyProjection.stereographic:
        final k = 2 / (1 + cosc);
        x = k * math.cos(lat2) * math.sin(lon2 - lon1);
        y =
            k *
            (math.cos(lat1) * math.sin(lat2) -
                math.sin(lat1) * math.cos(lat2) * math.cos(lon2 - lon1));
        break;

      case SkyProjection.orthographic:
        x = math.cos(lat2) * math.sin(lon2 - lon1);
        y =
            math.cos(lat1) * math.sin(lat2) -
            math.sin(lat1) * math.cos(lat2) * math.cos(lon2 - lon1);
        break;

      case SkyProjection.azimuthalEquidistant:
        final c = math.acos(cosc.clamp(-1.0, 1.0));
        if (c < 0.0001) {
          x = 0;
          y = 0;
        } else {
          final k = c / math.sin(c);
          x = k * math.cos(lat2) * math.sin(lon2 - lon1);
          y =
              k *
              (math.cos(lat1) * math.sin(lat2) -
                  math.sin(lat1) * math.cos(lat2) * math.cos(lon2 - lon1));
        }
        break;
    }

    final rotRad = rotationDeg * _deg2rad;
    final xRot = x * math.cos(rotRad) - y * math.sin(rotRad);
    final yRot = x * math.sin(rotRad) + y * math.cos(rotRad);

    final offset = Offset(
      screenCenter.dx - xRot * pixelsPerDegree * _rad2deg,
      screenCenter.dy - yRot * pixelsPerDegree * _rad2deg,
    );
    if (!offset.dx.isFinite || !offset.dy.isFinite) return null;
    return offset;
  }

  /// Analytic inverse of [_project] for each projection branch.
  (double lonDeg, double latDeg)? _inverse(
    Offset point, {
    required double centerLonDeg,
    required double centerLatDeg,
  }) {
    if (!pixelsPerDegree.isFinite || pixelsPerDegree <= 0) return null;

    // Screen pixels back to the projector's radian plane.
    final perRadian = pixelsPerDegree * _rad2deg;
    final xRot = (screenCenter.dx - point.dx) / perRadian;
    final yRot = (screenCenter.dy - point.dy) / perRadian;

    final rotRad = viewState.rotation * _deg2rad;
    final x = xRot * math.cos(rotRad) + yRot * math.sin(rotRad);
    final y = -xRot * math.sin(rotRad) + yRot * math.cos(rotRad);

    final rho = math.sqrt(x * x + y * y);
    if (!rho.isFinite) return null;
    if (rho < 1e-12) return (centerLonDeg, centerLatDeg);

    double c;
    switch (viewState.projection) {
      case SkyProjection.stereographic:
        c = 2 * math.atan(rho / 2);
        break;
      case SkyProjection.orthographic:
        if (rho > 1) return null; // outside the visible hemisphere
        c = math.asin(rho);
        break;
      case SkyProjection.azimuthalEquidistant:
        if (rho > math.pi) return null;
        c = rho;
        break;
    }

    final sinc = math.sin(c);
    final cosc = math.cos(c);
    final lon1 = centerLonDeg * _deg2rad;
    final lat1 = centerLatDeg * _deg2rad;

    final lat = math.asin(
      (cosc * math.sin(lat1) + y * sinc * math.cos(lat1) / rho).clamp(
        -1.0,
        1.0,
      ),
    );
    final lon =
        lon1 +
        math.atan2(
          x * sinc,
          rho * math.cos(lat1) * cosc - y * math.sin(lat1) * sinc,
        );

    if (!lon.isFinite || !lat.isFinite) return null;
    return (lon * _rad2deg, lat * _rad2deg);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SkyProjector &&
          runtimeType == other.runtimeType &&
          viewState == other.viewState &&
          screenCenter == other.screenCenter &&
          pixelsPerDegree == other.pixelsPerDegree &&
          latitude == other.latitude &&
          lstHours == other.lstHours;

  @override
  int get hashCode =>
      Object.hash(viewState, screenCenter, pixelsPerDegree, latitude, lstHours);
}
