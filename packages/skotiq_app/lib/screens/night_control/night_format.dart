// Every number, time and length Tonight prints, over skotiq_astro/format.dart.
//
// Times arrive on the operator's clock already (the view models' rule), so
// these only print; converting again would shift a site in another time zone
// twice. Tonight's own conventions sit on top of the shared formatters: a true
// minus sign, focuser steps grouped with a no-break space ("45 484"), degrees
// with "°C". Unknown input returns null, never "0".

import 'package:skotiq_astro/format.dart';

import '../../localization/skotiq_localizations.dart';
import '../../services/night_actions/night_text.dart';
import '../../utils/guide_distance.dart';

const String _minus = '−';
const String _groupSeparator = '\u00A0';

/// Marks a time or a length the estimator produced rather than one recorded.
const String kNightEstimatePrefix = '≈';

/// `≈03:40` when [estimated], else `03:40`.
String nightHmMaybeEstimated(DateTime onClock, {required bool estimated}) =>
    estimated
        ? '$kNightEstimatePrefix${ClockFormat.hm(onClock)}'
        : ClockFormat.hm(onClock);

/// `4 h 04 m`, `7 h`, `12 m`. A negative length reads as zero minutes.
String nightSpan(SkotiqLocalizations l10n, Duration d) {
  final minutes = d.isNegative ? 0 : d.inMinutes;
  final h = minutes ~/ 60;
  final m = minutes % 60;
  if (h == 0) return l10n.text('nightCtlM', params: {'m': '$m'});
  if (m == 0) return l10n.text('nightCtlH', params: {'h': '$h'});
  return l10n.text('nightCtlHm', params: {'h': '$h', 'm': pad2(m)});
}

/// `3h00`, `0h36`: the Plan rows' captured time.
String nightFilterTime(Duration d) {
  final minutes = d.isNegative ? 0 : d.inMinutes;
  return '${minutes ~/ 60}h${pad2(minutes % 60)}';
}

/// `2h06m`, `45m`, `0m`; with [signed], `+1h05m`, `−45m`: a length or an
/// hour angle in whole minutes, as the Mount tab shows it.
String nightHm(int minutes, {bool signed = false}) {
  final sign = !signed ? '' : (minutes < 0 ? _minus : '+');
  final magnitude = minutes.abs();
  if (magnitude < 60) return '$sign${magnitude}m';
  return '$sign${magnitude ~/ 60}h${pad2(magnitude % 60)}m';
}

/// `4h 12m`; null for no time at all.
String? nightDuration(double? seconds) {
  if (seconds == null || !seconds.isFinite || seconds <= 0) return null;
  return DurationFormat.seconds(seconds, style: DurationStyle.coarse);
}

/// [value] with [decimals] places and a true minus sign.
String nightFixed(double value, int decimals) {
  final text = value.toStringAsFixed(decimals);
  return text.startsWith('-') ? '$_minus${text.substring(1)}' : text;
}

/// `30`, `2.5`: a whole number without decimals, else one decimal.
String nightWholeOrOneDecimal(double value) => value == value.roundToDouble()
    ? value.toStringAsFixed(0)
    : value.toStringAsFixed(1);

/// `45 484`: thousands grouped with a no-break space.
String nightGrouped(int value) {
  final digits = value.abs().toString();
  final buffer = StringBuffer(value < 0 ? _minus : '');
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(_groupSeparator);
    buffer.write(digits[i]);
  }
  return buffer.toString();
}

/// `+0.02`, `−0.04`; a delta that rounds to zero carries no sign.
String nightSignedDelta(double delta, int decimals) {
  final text = delta.abs().toStringAsFixed(decimals);
  if (double.parse(text) == 0) return text;
  return delta > 0 ? '+$text' : '$_minus$text';
}

/// A focuser position with its unit: `25 000 steps`.
NightText nightFocuserSteps(int position) => NightText(
      'nightSessionFocuserSteps',
      params: <String, String>{'position': nightGrouped(position)},
    );

/// ` · HFR 2.10 px`, the HFR clause of a log line.
String nightHfrClause(double hfr) => ' · HFR ${nightFixed(hfr, 2)} px';

/// `−5.4°`: an angle or a temperature short enough for a quarter of a panel.
String nightDegrees(double value) => '${nightFixed(value, 1)}°';

/// `−05°23'06"`: a declination with a true minus sign.
String nightDec(double degrees) =>
    CoordinateFormat.decDense(degrees).replaceFirst('-', _minus);

/// `−10.0 °C`.
String nightCelsius(double value) => '${nightFixed(value, 1)} °C';

/// `Ha 180 s`, `180 s`, `Ha`; null when neither is known.
String? nightFilterExposure(String? filter, double? exposureSecs) {
  final parts = <String>[
    if (filter != null && filter.isNotEmpty) filter,
    if (exposureSecs != null && exposureSecs > 0)
      QuantityFormat.exposure(exposureSecs),
  ];
  return parts.isEmpty ? null : parts.join(' ');
}

/// A guide distance in arcseconds when [arcsecPerPixel] is known, else in
/// pixels; null stays null.
String? nightGuideDistance(double? px, double? arcsecPerPixel) =>
    px == null || !px.isFinite ? null : guideDistanceText(px, arcsecPerPixel);

/// `0.31 px`; null stays null.
String? nightPx(double? px, {int decimals = 2}) =>
    px == null || !px.isFinite ? null : '${px.toStringAsFixed(decimals)} px';

/// `8.2k`, `950`: a star mass.
String nightStarMass(double mass) => mass >= 10000
    ? '${(mass / 1000).toStringAsFixed(0)}k'
    : mass >= 1000
        ? '${(mass / 1000).toStringAsFixed(1)}k'
        : mass.toStringAsFixed(0);
