/// "Why this matters" explainers for the Night Narrator detail sheet.
///
/// Each event type (see the detector catalog in
/// `docs/night_narrator_design.md`) has a short, plain-language paragraph
/// (2–4 sentences). The tone is a knowledgeable
/// friend standing next to you at the eyepiece: specific, calm, and genuinely
/// excited for the discoveries — never a textbook, never an alarm.
///
/// It lives in the app layer because it is presentation; the core carries
/// the event type and data.
library;

import 'package:skotiq_core/services.dart' show NarratorEventType;

import '../../router/app_routes.dart';
import '../../router/analytics_route.dart';
import '../../router/settings_sections.dart';

/// Optional navigation hint for an explainer's action button. A detail sheet
/// uses [route] with GoRouter's `context.push` and labels the button [label].
/// `null` for an event type means "no actionable destination" — the sheet
/// omits the button rather than inventing a target.
class NarratorAction {
  /// GoRouter location, built with [AppRoutes].
  final String route;

  /// Button label, e.g. "Open Diagnostics".
  final String label;

  const NarratorAction({required this.route, required this.label});
}

/// Plain-language "why this matters" copy per event type. Null for a type
/// with no copy or one this build does not know; the detail sheet then hides
/// the explainer block.
String? narratorExplainerFor(NarratorEventType? type) => switch (type) {
      NarratorEventType.movingObject =>
        "Something in your field moved between frames against the fixed stars. "
            "Usually an asteroid, a comet, or a satellite caught mid-pass. The rate "
            "and brightness tell you which. If it's a real minor planet, a short "
            "follow-up set of frames can turn this into a genuine astrometric "
            "contribution.",
      NarratorEventType.lightCurveEvent =>
        "Your target's brightness has drifted well beyond its usual scatter for "
            "several frames running. Not noise, a real change in the star itself. "
            "A steady fade or brightening like this is exactly the signature of an "
            "eclipse, a transit, or a flare. Keep the cadence steady; the shape of "
            "the curve is the science.",
      NarratorEventType.periodFound =>
        "The photometry you've been gathering now folds onto a clean, repeating "
            "cycle, and the statistics say it's very unlikely to be chance. That "
            "period is a physical clock. An orbit, a rotation, or a pulsation. "
            "It's the kind of result that makes a night's worth of subs worth it.",
      NarratorEventType.transient =>
        "A clean, round point of light is sitting in your difference image where "
            "your deep template of this field was empty, and it matches nothing in "
            "the catalog. That's the classic signature of a genuine transient: a "
            "nova, a supernova, or an outburst nobody has logged yet. Re-image to "
            "confirm it's real and not a cosmic-ray hit, then it's worth a report "
            "to AAVSO or the TNS.",
      NarratorEventType.brightening =>
        "A source you've imaged before has jumped well above its usual brightness "
            "in this frame's difference image. A real change, not measurement "
            "scatter. Sudden brightening like this is how dwarf-nova outbursts, "
            "stellar flares, and AGN flickers announce themselves. Keep watching "
            "it: the rise and fall is the science.",
      NarratorEventType.mover =>
        "An elongated residual streaked across your difference image, and its "
            "shape says it moved between exposures rather than sitting still like a "
            "star. That's almost always a minor planet or a satellite caught "
            "mid-pass. A short follow-up set, timed and measured, can turn a "
            "passing streak into a real astrometric position.",
      NarratorEventType.limitingMag =>
        "This is how faint your rig is actually reaching tonight, measured from "
            "real stars rather than a spec sheet. Deeper limiting magnitude means "
            "fainter targets are within reach. When this number improves it usually "
            "means transparency, focus, or guiding just got better.",
      NarratorEventType.calibrationLocked =>
        "Your photometric zero-point has held steady across the last several "
            "frames, which means the sky and your optics are behaving and your "
            "brightness measurements can be trusted. Locked calibration is the "
            "foundation under every light curve and magnitude you'll report from "
            "tonight.",
      NarratorEventType.bestSeeing =>
        "The atmosphere just handed you your tightest stars of the night. This "
            "frame's FWHM is in the best slice of everything you've captured. These "
            "are the moments worth pointing your sharpest, faintest targets at. "
            "Seeing comes in pockets, so enjoy it while it lasts.",
      NarratorEventType.integration =>
        "You've crossed another whole hour of accumulated exposure on this "
            "target and filter. Integration time is the single biggest lever on "
            "signal-to-noise: more hours means smoother backgrounds and fainter "
            "detail surviving the stretch. Steady progress is how deep images get "
            "made.",
      NarratorEventType.transparencyTrend =>
        "The sky's clarity has been trending in one direction long enough to be "
            "a real change, not a passing wisp. Improving transparency lets more "
            "starlight through and deepens your frames; declining transparency "
            "quietly eats your faint signal. It's worth knowing which way the night "
            "is heading.",
      NarratorEventType.skyDarkness =>
        "Your sky-quality meter shows the background getting measurably darker "
            "as the night settles. Light domes fade, the Moon sets, the air "
            "steadies. A darker sky directly extends how faint you can go. This is "
            "the window to chase your most demanding targets.",
      NarratorEventType.cloudsVsFocus =>
        "The star count in one filter dropped well below its recent frames. "
            "The Narrator looks at what else changed: falling measured "
            "transparency or reported cloud points at clouds, a darker sky "
            "background points at something blocking the view, and softer stars "
            "under steady measured transparency point at focus. Without "
            "transparency or weather data it only reports what it measured, "
            "because a star-count drop alone cannot tell cloud from focus.",
      NarratorEventType.excellentTransparency =>
        "Transparency has been excellent and steady for a good stretch. The "
            "kind of clean, dark window that doesn't come every night. This is when "
            "your narrowest filters and faintest objects pay off the most. If "
            "you've been saving a hard target, now is the moment.",
      NarratorEventType.tilt =>
        "Stars toward one side of the frame are consistently softer than the "
            "rest, which points to the sensor sitting slightly out of plane with "
            "the optical axis. Sensor tilt. It robs sharpness from part of every "
            "sub and won't fix itself. The Diagnostics screen shows the per-corner "
            "map you'd use to chase it down.",
      NarratorEventType.focusDrift =>
        "Frames have been measuring softer than the same filter did right "
            "after the last autofocus, often as the temperature falls and the "
            "tube contracts. Frames that were rejected, off target, or dimmed by "
            "cloud or an obstruction are left out, so this reflects focus. A "
            "quick refocus pulls the stars back to where they belong.",
      NarratorEventType.gradient =>
        "A brightness gradient has been sitting on the same edge of your frames "
            "for several subs. Typically stray light, a neighbor's window, or a "
            "light-pollution dome leaking in from one direction. It complicates "
            "calibration and flattening later. Worth chasing the source or flagging "
            "the offending frames.",
      NarratorEventType.guidingDegraded =>
        "Your guiding RMS has stayed at least half again above its median of "
            "the last 30 minutes for several minutes. Readings taken while a "
            "dither settles, right after guiding starts, or around autofocus and "
            "flips are left out, so this is a real change. Loose guiding bloats "
            "stars and can trip your frame grader into rejecting subs; the guide "
            "graph usually shows whether it is balance, wind, or seeing.",
      NarratorEventType.clipping =>
        "Several frames in a row are clipping. Pixels pinned at the bright or "
            "dark rail where real data should be. Clipped highlights burn out star "
            "cores and clipped shadows crush faint structure, and neither comes "
            "back in processing. Easing exposure, gain, or offset usually recovers "
            "the headroom.",
      NarratorEventType.rejectBurst =>
        "Your auto-grader just rejected several consecutive frames for the same "
            "reason, so this isn't one unlucky sub. Something changed. The named "
            "cause points straight at the fix, whether that's focus, guiding, or a "
            "passing cloud. Catching a reject burst early saves a chunk of the "
            "night.",
      NarratorEventType.solveDrop =>
        "Plate solving was working and has now started failing on most recent "
            "frames. Since solving underpins centering, dithering, and meridian "
            "flips, a drop here can quietly derail the automation. It usually traces "
            "to clouds, focus loss, or a sudden star-count collapse.",
      NarratorEventType.pipelineFailure =>
        "A stage of the science pipeline failed to process a frame, so the "
            "measurements that stage produces are missing for it. One failure is "
            "rarely fatal, but a recurring one means a real problem upstream worth "
            "investigating. The Diagnostics screen has the detail on what broke.",
      NarratorEventType.integrationInterrupted => null,
      null => null,
    };

/// The action button per event type. Only types with a reachable, useful
/// destination have one; the detail sheet omits the button for the rest.
NarratorAction? narratorActionFor(NarratorEventType? type) => switch (type) {
      NarratorEventType.movingObject => NarratorAction(
          route: AppRoutes.observingAlerts(), label: 'Observing alerts'),
      NarratorEventType.lightCurveEvent => NarratorAction(
          route: AppRoutes.analytics(tab: AnalyticsTab.science),
          label: 'Open science analytics'),
      NarratorEventType.periodFound => NarratorAction(
          route: AppRoutes.analytics(tab: AnalyticsTab.science),
          label: 'Open science analytics'),
      NarratorEventType.transient => NarratorAction(
          route: AppRoutes.observingAlerts(), label: 'Observing alerts'),
      NarratorEventType.brightening => NarratorAction(
          route: AppRoutes.observingAlerts(), label: 'Observing alerts'),
      NarratorEventType.mover => NarratorAction(
          route: AppRoutes.observingAlerts(), label: 'Observing alerts'),
      NarratorEventType.limitingMag => NarratorAction(
          route: AppRoutes.analytics(tab: AnalyticsTab.science),
          label: 'Open science analytics'),
      NarratorEventType.calibrationLocked => NarratorAction(
          route: AppRoutes.analytics(tab: AnalyticsTab.science),
          label: 'Open science analytics'),
      NarratorEventType.bestSeeing => null,
      NarratorEventType.integration => null,
      NarratorEventType.transparencyTrend => null,
      NarratorEventType.skyDarkness => null,
      NarratorEventType.cloudsVsFocus => null,
      NarratorEventType.excellentTransparency => null,
      NarratorEventType.tilt => NarratorAction(
          route: AppRoutes.sessionOptics(), label: 'Open diagnostics'),
      NarratorEventType.focusDrift => null,
      NarratorEventType.gradient => NarratorAction(
          route: AppRoutes.sessionOptics(), label: 'Open diagnostics'),
      NarratorEventType.guidingDegraded => null,
      NarratorEventType.clipping => NarratorAction(
          route: AppRoutes.settings(SettingsSectionId.imageGrading),
          label: 'Grader settings'),
      NarratorEventType.rejectBurst => NarratorAction(
          route: AppRoutes.settings(SettingsSectionId.imageGrading),
          label: 'Grader settings'),
      NarratorEventType.solveDrop => null,
      NarratorEventType.pipelineFailure => NarratorAction(
          route: AppRoutes.sessionOptics(), label: 'Open diagnostics'),
      NarratorEventType.integrationInterrupted => null,
      null => null,
    };
