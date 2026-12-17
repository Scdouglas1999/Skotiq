// The guide calibrations Skotiq saw complete, and the "New site?" question:
// both ask whether the rig is still where, and as, it was set up.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/settings_dao.dart';
import '../models/phd2_models.dart' show Phd2CalibrationData;
import '../services/guiding/guide_calibration_record.dart';
import '../services/site_change/new_site.dart';
import '../utils/logging_service.dart' show Log;
import 'backend_provider.dart' show isRemoteClientProvider;
import 'database_provider.dart' show settingsDaoProvider;
import 'equipment_provider.dart';
import 'guiding_provider.dart'
    show calibrationStateProvider, hostGuidingMirrorActiveProvider;
import 'mount_site_provider.dart';
import 'profiles_provider.dart' show activeEquipmentProfileProvider;
import '../models/equipment/equipment_models.dart' show GuiderState;
import 'settings_provider.dart';

const _calibrationRecordKey = 'guiding.calibration_record';
const _siteMarkedNewKey = 'site.marked_new_at';
const _newSiteAskedKey = 'site.new_site_asked';

/// A value kept in the settings store as JSON, loaded once.
abstract class _StoredValue<T> extends StateNotifier<T?> {
  _StoredValue(this._dao, this._key) : super(null) {
    unawaited(_load());
  }

  final SettingsDao _dao;
  final String _key;
  final Completer<void> _loaded = Completer<void>();
  bool _written = false;

  /// Completes once the stored value has been read: until then the state is
  /// null whether or not a value is stored.
  Future<void> get loaded => _loaded.future;

  T decode(Object? json);
  Object? encode(T value);

  Future<void> _load() async {
    try {
      final raw = await _dao.getSetting(_key);
      if (!mounted || _written || raw == null) return;
      state = decode(jsonDecode(raw));
    } on FormatException catch (e) {
      Log.warning('Ignoring $_key: $e', source: 'SiteAndCalibration');
    } catch (e) {
      // A notice's record that cannot be read leaves the notice out; the
      // guider and the site work without it.
      Log.warning('Could not read $_key: $e', source: 'SiteAndCalibration');
    } finally {
      _loaded.complete();
    }
  }

  Future<void> write(T value) async {
    _written = true;
    state = value;
    await _dao.setSetting(_key, jsonEncode(encode(value)));
  }
}

class GuideCalibrationRecordNotifier
    extends _StoredValue<GuideCalibrationRecord> {
  GuideCalibrationRecordNotifier(SettingsDao dao)
    : super(dao, _calibrationRecordKey);

  @override
  GuideCalibrationRecord decode(Object? json) =>
      GuideCalibrationRecord.fromJson(json! as Map<String, dynamic>);

  @override
  Object? encode(GuideCalibrationRecord value) => value.toJson();
}

/// The last PHD2 calibration Skotiq saw complete on this computer.
final guideCalibrationRecordProvider =
    StateNotifierProvider<
      GuideCalibrationRecordNotifier,
      GuideCalibrationRecord?
    >((ref) => GuideCalibrationRecordNotifier(ref.watch(settingsDaoProvider)));

class SiteMarkedNewNotifier extends _StoredValue<DateTime> {
  SiteMarkedNewNotifier(SettingsDao dao) : super(dao, _siteMarkedNewKey);

  @override
  DateTime decode(Object? json) => DateTime.parse(json! as String);

  @override
  Object? encode(DateTime value) => value.toUtc().toIso8601String();
}

/// When the operator last said the rig is at a new site: polar alignment and
/// guide calibration made before it were made somewhere else.
final siteMarkedNewAtProvider =
    StateNotifierProvider<SiteMarkedNewNotifier, DateTime?>(
      (ref) => SiteMarkedNewNotifier(ref.watch(settingsDaoProvider)),
    );

/// Records [calibration], which PHD2 now holds, as one Skotiq saw complete,
/// with the guide setup and site it was made on.
Future<void> recordCompletedCalibration(
  Ref ref,
  Phd2CalibrationData calibration, {
  DateTime? at,
}) async {
  if (ref.read(hostGuidingMirrorActiveProvider)) return;
  if (!calibration.isCalibrated) return;
  final guider = ref.read(guiderStateProvider);
  final site = ref.read(appObserverLocationProvider);
  final profile = ref.read(activeEquipmentProfileProvider);
  await ref
      .read(guideCalibrationRecordProvider.notifier)
      .write(
        GuideCalibrationRecord(
          at: at ?? DateTime.now(),
          raRate: calibration.raRate,
          decRate: calibration.decRate,
          rotationAngle: calibration.rotationAngle,
          pixelScale: guider.pixelScaleArcsecPerPixel,
          guideCamera: _guideCameraOf(profile?.guideCameraName, guider),
          latitude: site?.latitude,
          longitude: site?.longitude,
        ),
      );
}

String? _guideCameraOf(String? profileName, GuiderState guider) {
  final name = profileName?.trim();
  if (name != null && name.isNotEmpty) return name;
  return guider.deviceName;
}

/// How [calibration] stands: its age when Skotiq saw it made, and what
/// changed since. Null while PHD2 holds no calibration. A notice only:
/// nothing here stops or holds guiding.
GuideCalibrationStanding? guideCalibrationStandingOf(
  T Function<T>(ProviderListenable<T>) read,
  Phd2CalibrationData calibration,
) {
  // The record is the host's: a linked client has none of its own to read.
  if (read(isRemoteClientProvider)) return null;
  final guider = read(guiderStateProvider);
  final site = read(appObserverLocationProvider);
  final profile = read(activeEquipmentProfileProvider);
  return guideCalibrationStanding(
    calibrated: calibration.isCalibrated,
    raRate: calibration.raRate,
    decRate: calibration.decRate,
    rotationAngle: calibration.rotationAngle,
    record: read(guideCalibrationRecordProvider),
    now: DateTime.now(),
    pixelScale: guider.pixelScaleArcsecPerPixel,
    guideCamera: _guideCameraOf(profile?.guideCameraName, guider),
    latitude: site?.latitude,
    longitude: site?.longitude,
    siteMarkedNewAt: read(siteMarkedNewAtProvider),
  );
}

/// [guideCalibrationStandingOf] the guider's calibration, kept current.
final guideCalibrationStandingProvider = Provider<GuideCalibrationStanding?>(
  (ref) => guideCalibrationStandingOf(
    ref.watch,
    ref.watch(calibrationStateProvider),
  ),
);

class NewSiteAskedNotifier extends _StoredValue<Set<String>> {
  NewSiteAskedNotifier(SettingsDao dao) : super(dao, _newSiteAskedKey);

  @override
  Set<String> decode(Object? json) => (json! as List).cast<String>().toSet();

  @override
  Object? encode(Set<String> value) => value.toList()..sort();
}

final _newSiteAskedProvider =
    StateNotifierProvider<NewSiteAskedNotifier, Set<String>?>(
      (ref) => NewSiteAskedNotifier(ref.watch(settingsDaoProvider)),
    );

/// How long the site on this computer must stay put before a move is asked
/// about: typing a latitude and then a longitude is one move, not two.
const newSiteSettleTime = Duration(seconds: 3);

/// The "New site?" question waiting for the operator, or null. Raised when
/// the mount reports, or this computer stores, a site further than
/// `newSitePromptKm` from the stored one; asked once per place, and only on
/// the machine that owns the rig.
class NewSitePromptNotifier extends StateNotifier<NewSiteCandidate?> {
  NewSitePromptNotifier(this._ref, {Duration settleTime = newSiteSettleTime})
    : _settleTime = settleTime,
      super(null) {
    _ref.listen(appObserverLocationProvider, (previous, next) {
      if (previous == null || next == null) return;
      // The site before the first edit of a burst is the one compared with.
      _siteBeforeEdits ??= (
        latitude: previous.latitude,
        longitude: previous.longitude,
      );
      _settle?.cancel();
      _settle = Timer(_settleTime, () {
        final before = _siteBeforeEdits;
        _siteBeforeEdits = null;
        final now = _ref.read(appObserverLocationProvider);
        if (before == null || now == null) return;
        unawaited(
          consider(
            latitude: now.latitude,
            longitude: now.longitude,
            elevation: now.elevation,
            source: NewSiteSource.thisComputer,
            storedLatitude: before.latitude,
            storedLongitude: before.longitude,
            storedIsCandidate: true,
          ),
        );
      });
    });
    _ref.listen(pendingMountSiteReconciliationProvider, (_, next) {
      final latitude = next?.mountLatitudeDeg;
      final longitude = next?.mountLongitudeDeg;
      if (latitude == null || longitude == null) return;
      final stored = _ref.read(appObserverLocationProvider);
      unawaited(
        consider(
          latitude: latitude,
          longitude: longitude,
          elevation: next?.mountElevationM,
          source: NewSiteSource.mount,
          storedLatitude: stored?.latitude,
          storedLongitude: stored?.longitude,
        ),
      );
    }, fireImmediately: true);
    _ref.onDispose(() => _settle?.cancel());
  }

  final Ref _ref;
  final Duration _settleTime;
  Timer? _settle;
  ({double latitude, double longitude})? _siteBeforeEdits;

  /// Asks about [latitude], [longitude] when it is far enough from the
  /// stored site and was not asked about before.
  Future<void> consider({
    required double latitude,
    required double longitude,
    required NewSiteSource source,
    required double? storedLatitude,
    required double? storedLongitude,
    double? elevation,
    bool storedIsCandidate = false,
  }) async {
    if (_ref.read(isRemoteClientProvider)) return;
    final asked = _ref.read(_newSiteAskedProvider.notifier);
    await asked.loaded;
    if (!mounted) return;
    final settings = _ref.read(appSettingsProvider).valueOrNull;
    if (settings == null) return;
    final candidate = newSiteCandidate(
      promptKm: settings.newSitePromptKm,
      storedLatitude: storedLatitude,
      storedLongitude: storedLongitude,
      latitude: latitude,
      longitude: longitude,
      elevation: elevation,
      source: source,
      storedIsCandidate: storedIsCandidate,
      askedKeys: _ref.read(_newSiteAskedProvider) ?? const {},
    );
    if (candidate != null) state = candidate;
  }

  /// Carries out [choices] about [candidate], the question the operator
  /// answered, for what is data (the site, the stale mark); the horizon and
  /// the output folder are pages the caller opens.
  Future<void> answer(
    NewSiteCandidate candidate,
    NewSiteChoices choices,
  ) async {
    _clear(candidate);
    await _remember(candidate);
    if (choices.updateSite && !candidate.storedIsCandidate) {
      await _ref
          .read(appSettingsProvider.notifier)
          .updateLocation(
            latitude: candidate.latitude,
            longitude: candidate.longitude,
            elevation: candidate.elevation,
          );
    }
    if (choices.markAlignmentStale) {
      await _ref.read(siteMarkedNewAtProvider.notifier).write(DateTime.now());
    }
  }

  /// Not a new site, or not now: [candidate]'s place is not asked about
  /// again.
  Future<void> dismiss(NewSiteCandidate candidate) async {
    _clear(candidate);
    await _remember(candidate);
  }

  /// A newer question that arrived while [candidate] was up stays.
  void _clear(NewSiteCandidate candidate) {
    if (identical(state, candidate)) state = null;
  }

  Future<void> _remember(NewSiteCandidate candidate) async {
    final notifier = _ref.read(_newSiteAskedProvider.notifier);
    await notifier.loaded;
    final asked = {...?_ref.read(_newSiteAskedProvider), candidate.key};
    await notifier.write(asked);
  }
}

final newSitePromptProvider =
    StateNotifierProvider<NewSitePromptNotifier, NewSiteCandidate?>(
      NewSitePromptNotifier.new,
    );
