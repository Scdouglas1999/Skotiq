import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import '../utils/confirm_dialog.dart';
import '../utils/snackbar_helper.dart';
import 'site_detection.dart';

/// Detect location as every control that offers it runs it: [detect] looks
/// the position up (with consent, see [detectSite]), and the result is told.
/// A precise fix is stored and said; an approximate one is offered to the
/// operator, and [accept] stores it only once they say so; no fix says why
/// and how to set the site another way.
Future<void> detectSiteAndTell(
  BuildContext context,
  WidgetRef ref, {
  required Future<SiteDetection?> Function() detect,
  required Future<SiteDetected?> Function(SiteEstimated estimate) accept,
}) async {
  try {
    final detection = await detect();
    if (detection == null || !context.mounted) return;
    switch (detection) {
      case SiteNotFound(:final attempt):
        context.showWarningSnackBar(
          '${attempt.failureMessage} Search for a place by name, or enter '
          'coordinates.',
        );
      case SiteEstimated():
        await _offerEstimate(context, detection, accept);
      case SiteDetected():
        final elevation = ref.read(appSettingsProvider).value?.elevation;
        context.showSuccessSnackBar(
          'Coordinates set to ${detection.where}. '
          '${detection.fix.explanation} '
          '${switch (detection.measuredElevation) {
            final m? => 'Elevation set to ${m.toStringAsFixed(0)} m from '
                'the GPS fix.',
            null => detection.keptElevation
                ? elevation == null
                    ? 'Elevation kept.'
                    : 'Elevation kept at ${elevation.toStringAsFixed(0)} m.'
                : 'Elevation cleared to 0 m. Enter the elevation for this '
                    'site.',
          }} '
          '${_refinementNudge(detection.attempt)}',
        );
    }
  } catch (e) {
    if (context.mounted) {
      context.showErrorSnackBar(
        'Could not detect a location: ${userFacingError(e)}',
      );
    }
  }
}

/// An approximate position is the operator's to accept: until then it is not
/// the observing site.
Future<void> _offerEstimate(
  BuildContext context,
  SiteEstimated estimate,
  Future<SiteDetected?> Function(SiteEstimated estimate) accept,
) async {
  final accepted = await ConfirmDialog.show(
    context: context,
    title: 'Approximate location',
    message: 'Near ${estimate.where}. ${estimate.fix.explanation} '
        'Use it as your observing site? Search for a place or enter '
        'coordinates for a precise one. '
        '${_refinementNudge(estimate.attempt)}',
    confirmLabel: 'Use this location',
  );
  if (!accepted || !context.mounted) return;
  final stored = await accept(estimate);
  if (stored == null || !context.mounted) return;
  context.showSuccessSnackBar(
    'Coordinates set to ${stored.where}. '
    '${stored.keptElevation ? '' : 'Elevation cleared to 0 m. Enter the '
        'elevation for this site.'}',
  );
}

/// What to do about a fix that may be wrong.
///
/// A switched-off radio is the one cause the operator can remove, so it takes
/// priority over the generic nudge: pointing someone at the map when a
/// precise fix is one tap away is the worse advice.
String _refinementNudge(PositioningAttempt attempt) => attempt.canRetryWithWifi
    ? 'Turn Wi-Fi on for a precise fix.'
    : 'Refine on the map if it is off.';
