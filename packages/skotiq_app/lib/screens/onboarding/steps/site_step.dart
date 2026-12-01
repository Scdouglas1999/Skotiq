import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_astro/skotiq_astro.dart'
    show SiteEntry, roundSiteEstimate, siteFieldText;

import '../../../services/site_detection.dart';
import '../../../utils/snackbar_helper.dart';
import '../../../widgets/geolocation_consent.dart';
import '../../../widgets/site/place_search.dart';
import '../../../widgets/site/site_editor.dart';

/// Why the observing-site step will not let the wizard advance, or null when the
/// current entry is acceptable.
///
/// The step owns the in-progress field text, so the wizard shell cannot
/// re-derive validity from the onboarding draft or from persisted settings — a
/// rejected coordinate never reaches either. The shell reads this before Next
/// and "Skip this step" advance, which is what stops an out-of-range entry from
/// being waved through with its red error still on screen.
final onboardingSiteEntryErrorProvider = StateProvider<String?>((ref) => null);

const Key onboardingSiteLatitudeKey = Key('onboarding.site.latitude');
const Key onboardingSiteLongitudeKey = Key('onboarding.site.longitude');

/// The approximate-location lookup that *offers* a starting point. Injected so
/// tests exercise the suggestion UI without reaching the network.
typedef ApproximateLocationLookup = Future<(double, double, String?)?>
    Function();

final onboardingApproximateLocationProvider =
    Provider<ApproximateLocationLookup>(
  (ref) => GeolocationService.fetchLocation,
);

/// Observing-site step.
///
/// The rest of the wizard builds an equipment profile; this step captures the
/// one piece of setup that is not equipment — where the user observes from.
/// With no site on record every location-driven surface falls back to its
/// "your location is not set" state.
///
/// Unlike the device steps this writes straight through to app settings via
/// [appSettingsProvider] rather than the onboarding draft: the coordinates are
/// global observer settings, not per-profile. The step is optional — a user
/// setting up indoors during the day can skip it and be nudged from the
/// next-steps screen.
///
/// Two rules keep a site the user never chose out of the database:
///
///  * **An unusable entry reverts to what the step started with.** Typing "100"
///    transits the in-range prefixes "1" and "10", so persisting each keystroke
///    would put 10°N on record. Whenever the pair is incomplete or out of range
///    the step puts back the coordinates it was seeded with — synchronously, so
///    Next cannot arrive before the commit — and a typo can neither invent a
///    site nor destroy the one already saved.
///  * **An IP estimate is a suggestion, never a default.** It is offered as a
///    labelled starting point the user accepts explicitly, never written to
///    settings behind their back; `location_sync_service.dart` owns why. The
///    explicit "Use my current location" path is different: the operator asked
///    for a fix, consented to the outbound request, and is told when the
///    answer came from the internet rather than a receiver.
class OnboardingSiteStep extends ConsumerStatefulWidget {
  const OnboardingSiteStep({super.key});

  @override
  ConsumerState<OnboardingSiteStep> createState() => _OnboardingSiteStepState();
}

class _OnboardingSiteStepState extends ConsumerState<OnboardingSiteStep> {
  final _latController = TextEditingController();
  final _lonController = TextEditingController();
  final _elevController = TextEditingController();
  late final _editor = SiteEditorController(target: SettingsSiteTarget(ref));

  String? _latError;
  String? _lonError;
  String? _elevError;

  /// The site as it stood when the step was entered. An entry that is not a
  /// usable coordinate pair restores these rather than leaving a partially typed
  /// value on record.
  double _baselineLat = 0.0;
  double _baselineLon = 0.0;

  /// Guards the one-time controller seed from persisted settings. Re-seeding on
  /// every rebuild would fight the user's in-progress typing.
  bool _seeded = false;

  /// IP-derived starting point, offered only when there is no site on record.
  (double, double, String?)? _ipEstimate;

  /// The approximate fix "Use my current location" found, offered in the same
  /// banner as [_ipEstimate]; accepting it stores it the way a precise fix is
  /// stored.
  SiteEstimated? _detectedEstimate;
  bool _ipLookupStarted = false;
  bool _ipLookupRunning = false;

  @override
  void initState() {
    super.initState();
    _editor.addListener(_onEditorChanged);
  }

  void _onEditorChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _latController.dispose();
    _lonController.dispose();
    _elevController.dispose();
    _editor.dispose();
    super.dispose();
  }

  SiteEntry get _entry => SiteEntry(
        latitude: _latController.text,
        longitude: _lonController.text,
        elevation: _elevController.text,
      );

  /// Prefill the fields from persisted settings, but only when the user has an
  /// actual site on record. lat/lon both at 0.0 is the "null island" default,
  /// not a real Gulf-of-Guinea observatory, so we leave the fields blank there
  /// to prompt real entry rather than seeding a misleading 0/0.
  void _seedFrom(AppSettingsState settings) {
    if (_seeded) return;
    _seeded = true;
    final hasSite = settings.hasObserverLocation;
    _baselineLat = settings.latitude;
    _baselineLon = settings.longitude;
    if (hasSite) {
      _latController.text = siteFieldText(settings.latitude);
      _lonController.text = siteFieldText(settings.longitude);
    }
    if (settings.elevation != 0.0) {
      _elevController.text = settings.elevation.toStringAsFixed(0);
    }
    // Re-publish the blocking reason for the seeded text. The provider outlives
    // this widget, so a stale reason left by an earlier visit would otherwise
    // block Next until the user happened to touch a field. Seeded values are
    // always valid, so this normally clears it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _publishBlockingReason();
    });
    // Deliberately NO lookup here. Skotiq is routinely installed on
    // isolated observatory networks, so arriving on this step makes no outbound
    // request: the offer waits for an explicit [_lookUpIpEstimate].
  }

  /// True when the coordinate fields hold a usable pair, so the "no site on
  /// record" offer has been answered.
  ///
  /// Derived rather than latched at seed time: a one-shot flag would leave the
  /// banner directly above the fields reading "No site on record yet", and
  /// still offering to estimate one, after "Use my current location" filled
  /// them in.
  bool get _siteEntered => _entry.hasSite;

  /// Fetch an approximate position to *offer*, once the operator has asked for
  /// it and agreed to the request. Failure is silent: a first run with no
  /// network must show manual entry, not an error the user cannot act on.
  Future<void> _lookUpIpEstimate() async {
    if (_ipLookupRunning) return;
    final consented = await ensureGeolocationConsent(
      context,
      ref,
      outcome: kGeolocationOffersEstimateOutcome,
      // This offer is the IP tier alone: it never scans for Wi-Fi, so it must
      // not ask for — or silently inherit — consent to send the networks
      // around the house anywhere.
      includeWifiScan: false,
    );
    if (!consented || !mounted) return;
    setState(() {
      _ipLookupStarted = true;
      _ipLookupRunning = true;
    });
    final estimate = await ref.read(onboardingApproximateLocationProvider)();
    if (!mounted) return;
    setState(() {
      _ipLookupRunning = false;
      _detectedEstimate = null;
      _ipEstimate = estimate;
    });
  }

  /// Accept the IP estimate as the starting point. This is the only path by
  /// which an IP-derived coordinate reaches settings, and it requires a click.
  Future<void> _applyIpEstimate() async {
    final detected = _detectedEstimate;
    if (detected != null) {
      final stored = await _editor.accept(context, ref, detected);
      if (stored == null || !mounted) return;
      setState(() {
        _detectedEstimate = null;
        _ipEstimate = null;
      });
      _showStored(stored);
      return;
    }
    final estimate = _ipEstimate;
    if (estimate == null) return;
    final (lat, lon, _) = estimate;
    _latController.text = siteFieldText(roundSiteEstimate(lat));
    _lonController.text = siteFieldText(roundSiteEstimate(lon));
    _onFieldChanged();
  }

  /// Put a searched place in the fields, the same way typing it would.
  void _applyPlace(PlaceSearchHit hit) {
    _latController.text = siteFieldText(roundSiteEstimate(hit.latitude));
    _lonController.text = siteFieldText(roundSiteEstimate(hit.longitude));
    final elevation = hit.elevation;
    _elevController.text =
        elevation == null ? '' : elevation.round().toString();
    _editor.placeSearch.clear();
    _onFieldChanged();
  }

  /// Validate every field on each keystroke so the inline error is immediate,
  /// publish the shell's blocking reason, then reconcile settings.
  void _onFieldChanged() {
    final entry = _entry;
    setState(() {
      _latError = entry.latitudeError;
      _lonError = entry.longitudeError;
      _elevError = entry.elevationError;
    });
    _publishBlockingReason();
    unawaited(_commitIfValid());
  }

  void _publishBlockingReason() {
    ref.read(onboardingSiteEntryErrorProvider.notifier).state =
        _entry.blockingReason;
  }

  /// Reconcile persisted settings with what is currently in the fields.
  ///
  /// Exactly three outcomes, evaluated against the *whole* field text rather
  /// than the keystroke that arrived:
  ///
  ///  * a valid, complete pair → persist it;
  ///  * both fields cleared → persist the unset 0/0 sentinel, so the database
  ///    agrees with the blank fields on screen instead of keeping a coordinate
  ///    the user just deleted;
  ///  * anything else (out of range, unparseable, or only one of the pair) →
  ///    restore the baseline. This is what keeps a rejected "100" from leaving
  ///    its in-range prefix "10" on record, and equally keeps a typo from
  ///    destroying a site that was already saved.
  Future<void> _commitIfValid() async {
    if (!mounted) return;
    final entry = _entry;
    final double latitude;
    final double longitude;
    if (entry.hasSite) {
      latitude = entry.latitudeDeg!;
      longitude = entry.longitudeDeg!;
    } else if (entry.isCleared) {
      latitude = 0.0;
      longitude = 0.0;
    } else {
      latitude = _baselineLat;
      longitude = _baselineLon;
    }
    final elevation = entry.elevationM;

    final current = ref.read(appSettingsProvider).valueOrNull;
    if (current != null &&
        current.latitude == latitude &&
        current.longitude == longitude &&
        (elevation == null || current.elevation == elevation)) {
      return;
    }
    await _editor.target.store(
      latitude: latitude,
      longitude: longitude,
      elevation: elevation,
    );
  }

  /// "Use my current location": [detectSite], then the fields show what was
  /// stored.
  Future<void> _useDeviceLocation({bool mayEnableWifiRadio = false}) async {
    try {
      final detection = await _editor.detect(
        context,
        ref,
        mayEnableWifiRadio: mayEnableWifiRadio,
      );
      if (detection == null || !mounted) return;
      switch (detection) {
        case SiteNotFound(:final attempt):
          context.showWarningSnackBar(
            '${attempt.failureMessage} Enter your coordinates below, or skip '
            'and set the site later in Settings > Location.',
          );
        // Offered like the internet estimate: nothing is stored until the
        // operator presses Use this.
        case SiteEstimated(:final latitude, :final longitude, :final fix):
          setState(() {
            _ipLookupStarted = true;
            _detectedEstimate = detection;
            _ipEstimate = (latitude, longitude, fix.locationName);
          });
        case SiteDetected():
          _showStored(detection);
      }
    } catch (error) {
      if (mounted) {
        context.showErrorSnackBar(
            'Could not read device location: ${userFacingError(error)}');
      }
    }
  }

  /// Show the site [detection] stored in the fields, and say where it came
  /// from.
  void _showStored(SiteDetected detection) {
    final fix = detection.fix;
    _latController.text = siteFieldText(detection.latitude);
    _lonController.text = siteFieldText(detection.longitude);
    final measured = detection.measuredElevation;
    if (measured != null) {
      _elevController.text = siteFieldText(measured);
    } else if (!detection.keptElevation) {
      _elevController.clear();
    }
    setState(() {
      _latError = null;
      _lonError = null;
      if (!detection.keptElevation) _elevError = null;
    });
    _publishBlockingReason();
    context.showSuccessSnackBar(
      'Coordinates set to ${detection.where}. ${fix.explanation}'
      '${measured != null ? ' Elevation ${measured.toStringAsFixed(0)} m '
          'from the GPS fix.' : detection.keptElevation ? '' : ' Elevation '
          'cleared: enter the elevation for this site.'}'
      // The wizard has no map and no place search, so the nudge points at the
      // fields directly below.
      '${fix.isPrecise ? '' : detection.attempt.canRetryWithWifi ? ' Turn Wi-Fi on for a precise fix.' : ' Correct the coordinates below if it is off.'}',
    );
  }

  /// The IP estimate, presented as a suggestion with its provenance and its
  /// error budget stated plainly. It is deliberately not written into the
  /// coordinate fields until the user presses "Use this": a value sitting in the
  /// field looks like a value the app knows, and this one is a guess.
  Widget _buildIpEstimate() {
    final estimate = _ipEstimate;
    if (estimate != null) {
      return SkotiqBanner(
        icon: LucideIcons.globe,
        title: 'Approximate location from your IP address.',
        message:
            '${siteFieldText(estimate.$1)}°, ${siteFieldText(estimate.$2)}°'
            '${estimate.$3 != null ? ': ${estimate.$3}' : ''}. '
            'This is where your internet provider appears to be, not where '
            'your telescope is, so it can be tens of kilometers out. Use it '
            'as a starting point and correct it if you can.',
        action: SkotiqButton(
          label: 'Use this',
          variant: ButtonVariant.secondary,
          size: ButtonSize.small,
          onPressed: () => unawaited(_applyIpEstimate()),
        ),
      );
    }
    if (_ipLookupRunning) {
      return const SkotiqBanner(
        icon: LucideIcons.globe,
        title: 'Looking up an approximate location…',
      );
    }
    if (_ipLookupStarted) {
      return const SkotiqBanner(
        icon: LucideIcons.globe,
        tone: BannerTone.warning,
        title: 'Could not reach a geolocation service.',
        message: 'Enter your coordinates below.',
      );
    }
    return SkotiqBanner(
      icon: LucideIcons.globe,
      title: 'No site on record yet.',
      message: 'Skotiq can ask a third-party service to estimate your '
          'position from your public IP address. City-level, about 10 km. '
          'Nothing is sent until you ask.',
      action: SkotiqButton(
        label: 'Estimate from IP',
        variant: ButtonVariant.secondary,
        size: ButtonSize.small,
        onPressed: () => unawaited(_lookUpIpEstimate()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final settingsAsync = ref.watch(appSettingsProvider);

    return settingsAsync.when(
      loading: () => const Center(
        child: SkotiqMark(motion: SkotiqMarkMotion.loading, size: 36),
      ),
      error: (error, _) => SkotiqBanner(
        tone: BannerTone.error,
        title: 'Could not load location settings.',
        message: userFacingError(error),
      ),
      data: (settings) {
        _seedFrom(settings);
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionTitle(
                icon: LucideIcons.mapPin,
                title: 'Where do you observe?',
              ),
              Text(
                'Your site drives Tonight, the planner’s visibility and dark '
                'windows, meridian-flip timing, and the weather radar. You can '
                'change it any time in Settings > Location.',
                style: SkotiqTypography.bodySm.copyWith(
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: SkotiqTokens.spaceLg),
              Row(
                children: [
                  // Flexible so a phone column bounds the button and its label
                  // ellipsizes; unbounded it takes its full intrinsic width and
                  // overflows the row by 13 px at 390 px.
                  Flexible(
                    child: SkotiqButton(
                      icon: LucideIcons.locate,
                      label: 'Use my current location',
                      variant: ButtonVariant.secondary,
                      size: ButtonSize.small,
                      isLoading: _editor.locating,
                      onPressed:
                          _editor.locating ? null : () => _useDeviceLocation(),
                    ),
                  ),
                ],
              ),
              if (_editor.wifiRadioOffersPrecision) ...[
                const SizedBox(height: SkotiqTokens.spaceMd),
                SkotiqBanner(
                  icon: LucideIcons.wifi,
                  title: 'Turn Wi-Fi on for a precise fix.',
                  message: 'Wi-Fi is switched off, so the scan that places '
                      'you to within about 100 m was skipped. Skotiq '
                      'will switch it on, scan for nearby networks, and '
                      'switch it back off.',
                  action: SkotiqButton(
                    label: 'Scan',
                    variant: ButtonVariant.secondary,
                    size: ButtonSize.small,
                    isLoading: _editor.locating,
                    onPressed: _editor.locating
                        ? null
                        : () => unawaited(
                              _useDeviceLocation(mayEnableWifiRadio: true),
                            ),
                  ),
                ),
              ],
              if (!_siteEntered || _ipLookupRunning || _ipEstimate != null) ...[
                const SizedBox(height: SkotiqTokens.spaceMd),
                _buildIpEstimate(),
              ],
              const SizedBox(height: SkotiqTokens.spaceLg),
              // The same place search as Settings > Location: on a desktop
              // with no GPS a town name is the quickest accurate answer.
              FormRow(
                label: 'Search place',
                help: 'Town or observatory by name',
                child: PlaceSearchInput(search: _editor.placeSearch),
              ),
              // Under the field, in the form's control column.
              LayoutBuilder(
                builder: (context, constraints) => Padding(
                  padding: EdgeInsets.only(
                    left: FormRow.resolveLabelWidth(
                          FormRow.defaultLabelWidth,
                          constraints.maxWidth,
                        ) +
                        FormRow.columnGap,
                  ),
                  child: PlaceSearchResults(
                    search: _editor.placeSearch,
                    onPicked: _applyPlace,
                  ),
                ),
              ),
              const SizedBox(height: FormRow.rowGap),
              // One form, one label column: side by side, latitude and
              // longitude left a 42 px field on a phone.
              _CoordinateField(
                fieldKey: onboardingSiteLatitudeKey,
                controller: _latController,
                label: 'Latitude',
                hint: 'e.g. 40.71 or 40 42 36 N',
                suffix: '°',
                helper: 'Decimal degrees or degrees, minutes, seconds. '
                    'Positive is North, negative is South',
                acceptsDms: true,
                errorText: _latError,
                onChanged: _onFieldChanged,
              ),
              const SizedBox(height: FormRow.rowGap),
              _CoordinateField(
                fieldKey: onboardingSiteLongitudeKey,
                controller: _lonController,
                label: 'Longitude',
                hint: 'e.g. -74.01 or 74 0 36 W',
                suffix: '°',
                helper: 'Decimal degrees or degrees, minutes, seconds. '
                    'Positive is East, negative is West',
                acceptsDms: true,
                errorText: _lonError,
                onChanged: _onFieldChanged,
              ),
              const SizedBox(height: FormRow.rowGap),
              _CoordinateField(
                controller: _elevController,
                label: 'Elevation',
                hint: 'e.g. 120',
                suffix: 'm',
                helper: 'Optional. Height above sea level, in meters',
                errorText: _elevError,
                onChanged: _onFieldChanged,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A labelled site input: a label, a [SkotiqTextField] and a muted helper
/// line. Mirrors the numeric-field styling used by the camera-defaults step.
class _CoordinateField extends StatelessWidget {
  const _CoordinateField({
    required this.controller,
    required this.label,
    required this.hint,
    required this.helper,
    required this.suffix,
    required this.onChanged,
    this.errorText,
    this.acceptsDms = false,
    this.fieldKey,
  });

  final Key? fieldKey;
  final TextEditingController controller;
  final String label;
  final String hint;
  final String helper;
  final String suffix;
  final String? errorText;
  final VoidCallback onChanged;

  /// Latitude and longitude take whatever [parseSiteAngle] reads, so the
  /// degree marks and hemisphere letters of `40°42'46" N` reach the parser.
  /// Filtering them out turned that into `404246`.
  final bool acceptsDms;

  @override
  Widget build(BuildContext context) {
    return FormRow(
      label: label,
      help: helper,
      child: SkotiqTextField(
        key: fieldKey,
        controller: controller,
        hint: hint,
        suffix: suffix,
        errorText: errorText,
        mono: true,
        keyboardType: acceptsDms
            ? TextInputType.text
            : const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
        inputFormatters: acceptsDms
            ? null
            : [FilteringTextInputFormatter.allow(RegExp(r'[0-9\-\.]'))],
        onChanged: (_) => onChanged(),
      ),
    );
  }
}
