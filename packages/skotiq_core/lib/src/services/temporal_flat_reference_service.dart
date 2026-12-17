import 'dart:io';

import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:path/path.dart' as p;

import '../database/daos/settings_dao.dart';

import '../backend/roles/host_data/calibration_library.dart';
import '../database/database.dart';
import '../database/rows/frame_gain.dart';
import '../database/rows/frame_type_record.dart';
import '../models/calibration/calibration_library_models.dart';
import '../models/calibration/flat_reference.dart';
import '../models/imaging/imaging_models.dart' show FrameType;
import '../settings/store_settings.dart';
import '../utils/logging_service.dart';
import 'calibration/calibration_selection.dart';
import 'calibration/calibration_frame_groups.dart' show masterOffSetPoint;
import 'calibration_backlog_service.dart';
import 'frame_header.dart';

typedef _Reference = ({
  String path,
  CalibrationKey setup,
  FrameHeader header,
  int? profile,
  DateTime first,
  DateTime last,
  CalibrationBacklogGroup? raw,
});

/// Looks up physical flats on the imaging host. Observation time, including
/// for archived lights, determines which compatible reference is closest.
class TemporalFlatReferenceService {
  TemporalFlatReferenceService(
    this._db,
    this._library,
    this._backlog, {
    FrameHeaderReader readHeader = readFrameHeader,
  }) : _read = readHeader;

  final SkotiqDatabase _db;
  final CalibrationLibrary _library;
  final CalibrationBacklogService _backlog;
  final FrameHeaderReader _read;
  Future<List<_Reference>>? _inventory;
  DateTime _refresh = DateTime.fromMillisecondsSinceEpoch(0);
  final _darkHeaders = <String, FrameHeader?>{};
  final _builds = <String, Future<String>>{};
  // Retry an unavailable pedestal or raw set when the library is polled again.
  final _unavailable = <String>{};

  static DateTime? _observed(FrameHeader h) {
    final text = h.string('DATE-OBS');
    if (text == null) return null;
    final parsed = DateTime.tryParse(text);
    if (parsed == null || parsed.isUtc) return parsed;
    return DateTime.tryParse('${text}Z') ?? parsed;
  }

  Future<FrameHeader?> _header(String path) async {
    try {
      return await _read(path);
    } catch (e) {
      Log.warning(
        'Cannot read flat matching metadata for $path: $e',
        source: 'Temporal Flats',
      );
      return null;
    }
  }

  Future<String?> findForLight(
    String lightPath, {
    String? filter,
    int? equipmentProfileId,
  }) async => (await referenceForLight(
    lightPath,
    filter: filter,
    equipmentProfileId: equipmentProfileId,
  ))?.path;

  /// The flat [findForLight] picks, with when its flats were taken and when
  /// the light was.
  Future<FlatReference?> referenceForLight(
    String lightPath, {
    String? filter,
    int? equipmentProfileId,
  }) async {
    final h = await _header(lightPath);
    if (h == null || h.imageSize == null) {
      return null;
    }
    final row = await _db.imagesDao.getLatestImageByFilePath(lightPath);
    final session = row?.sessionId;
    final profile =
        (session == null
            ? null
            : (await _db.sessionsDao.getSessionById(session))?.profileId) ??
        equipmentProfileId;
    return _find(
      CalibrationKey(
        type: CalibrationMasterType.flat,
        filter: h.filter ?? filter ?? row?.filter ?? '',
        gain: h.gain ?? row?.comparableGain,
        offset: h.offset ?? row?.offset,
        binX: h.binX ?? row?.binX ?? 1,
        binY: h.binY ?? row?.binY ?? 1,
        camera: h.instrument,
        readMode: h.readMode,
        opticalTrainId: h.string('OPTTRAIN'),
      ),
      h,
      profile,
      _observed(h) ?? row?.capturedAt ?? await File(lightPath).lastModified(),
      appliedFlat: h.string('FLATFILE'),
    );
  }

  /// A raw file's exposure-matched master dark, for subtraction before
  /// dividing by its flat. An unverified camera or temperature is insufficient.
  Future<String?> findDarkForLight(String lightPath) async {
    final light = await _header(lightPath);
    if (light == null ||
        light.imageSize == null ||
        light.instrument == null ||
        light.exposureSeconds == null ||
        light.exposureSeconds! <= 0 ||
        light.libraryTempC == null ||
        light.string('CALSTAT') != null ||
        light.string('DARKFILE') != null ||
        light.string('FLATFILE') != null ||
        light.string('BIASFILE') != null) {
      return null;
    }
    final tolerance = await _db.settingsDao.read(
      StoreSettings.darkTemperatureTolerance,
    );
    final exposureTolerance = await _db.settingsDao.read(
      StoreSettings.darkExposureTolerance,
    );
    final need = CalibrationKey(
      type: CalibrationMasterType.dark,
      exposureSecs: light.exposureSeconds,
      gain: light.gain,
      offset: light.offset,
      binX: light.binX ?? 1,
      binY: light.binY ?? 1,
      camera: light.instrument,
      readMode: light.readMode,
      temperatureC: light.libraryTempC,
    );
    final rule = CoverRule(
      exposureSecs: exposureTolerance,
      temperatureC: tolerance,
      unknownTemperatureCovers: false,
      unstatedSettingMatchesAny: false,
    );
    final candidates = await _library.listMasters(
      enrichFromHeaders: false,
      filter: CalibrationLibraryFilter(
        type: CalibrationMasterType.dark,
        exposureSeconds: light.exposureSeconds,
        exposureToleranceSecs: exposureTolerance,
        binX: need.binX,
        binY: need.binY,
        gain: light.gain,
      ),
    );
    for (final candidate in candidates) {
      final path = candidate.filePath;
      if (path == null || !await File(path).exists()) continue;
      final h = _darkHeaders[path] ??= await _header(path);
      if (h == null ||
          !_sameGrid(light, h) ||
          masterOffSetPoint(h, tolerance) != null) {
        continue;
      }
      final type = h.string('IMAGETYP')?.toLowerCase();
      final camera = h.instrument ?? candidate.cameraId;
      if (camera != light.instrument ||
          (type != null && !type.contains('dark'))) {
        continue;
      }
      final have = CalibrationKey(
        type: CalibrationMasterType.dark,
        exposureSecs: h.exposureSeconds ?? candidate.exposureSeconds,
        gain: h.gain ?? candidate.gain,
        offset: h.offset ?? candidate.offset,
        binX: h.binX ?? candidate.binX,
        binY: h.binY ?? candidate.binY,
        camera: camera,
        readMode: h.readMode ?? candidate.readoutMode,
        temperatureC: h.libraryTempC ?? candidate.temperature,
      );
      if (need.coveredBy(have, rule)) return path;
    }
    return null;
  }

  Future<String?> findForCapture({
    required int width,
    required int height,
    String? filter,
    int? equipmentProfileId,
    int? gain,
    int? offset,
    int? binX,
    int? binY,
    String? camera,
    DateTime? capturedAt,
  }) async => (await referenceForCapture(
    width: width,
    height: height,
    filter: filter,
    equipmentProfileId: equipmentProfileId,
    gain: gain,
    offset: offset,
    binX: binX,
    binY: binY,
    camera: camera,
    capturedAt: capturedAt,
  ))?.path;

  /// The flat [findForCapture] picks, with when its flats were taken.
  Future<FlatReference?> referenceForCapture({
    required int width,
    required int height,
    String? filter,
    int? equipmentProfileId,
    int? gain,
    int? offset,
    int? binX,
    int? binY,
    String? camera,
    DateTime? capturedAt,
  }) => _find(
    CalibrationKey(
      type: CalibrationMasterType.flat,
      filter: filter ?? '',
      gain: gain,
      offset: offset,
      binX: binX ?? 1,
      binY: binY ?? 1,
      camera: camera,
    ),
    FrameHeader({'NAXIS1': width, 'NAXIS2': height}),
    equipmentProfileId,
    capturedAt ?? DateTime.now(),
  );

  /// A given pixel must sample the same part of the physical detector.
  bool _sameGrid(FrameHeader light, FrameHeader flat) {
    if (light.imageSize != flat.imageSize) return false;
    for (final key in ['XORGSUBF', 'YORGSUBF', 'XBAYROFF', 'YBAYROFF']) {
      if ((light.integer(key) ?? 0) != (flat.integer(key) ?? 0)) return false;
    }
    if ((light.integer('NAXIS3') ?? 1) != (flat.integer('NAXIS3') ?? 1)) {
      return false;
    }
    final a = light.string('BAYERPAT'), b = flat.string('BAYERPAT');
    return a == null || b == null || a.toUpperCase() == b.toUpperCase();
  }

  Future<List<_Reference>> _load() async {
    final refs = <_Reference>[];
    final profiles = {
      for (final f in await _db.flatLibraryDao.getAllEntries())
        f.id: f.equipmentProfileId,
    };
    final indexed = await _library.listMasters(
      enrichFromHeaders: false,
      filter: const CalibrationLibraryFilter(type: CalibrationMasterType.flat),
    );
    final configured = await _db.settingsDao.read(
      StoreSettings.calibrationMasterFlatPath,
    );
    final paths = <String, CalibrationMasterRecord?>{
      for (final master in indexed)
        if (master.filePath case final path?) path: master,
    };
    if (configured != null && configured.isNotEmpty) {
      paths.putIfAbsent(configured, () => null);
    }
    for (final entry in paths.entries) {
      final path = entry.key, r = entry.value;
      if (!await File(path).exists()) continue;
      final h = await _header(path);
      if (h == null || h.imageSize == null) continue;
      final type = h.string('IMAGETYP')?.toLowerCase();
      if (type != null && !type.contains('flat')) continue;
      final date =
          _observed(h) ?? r?.createdAt ?? await File(path).lastModified();
      refs.add((
        path: path,
        header: h,
        profile: profiles[r?.id],
        first: date,
        last: date,
        raw: null,
        setup: CalibrationKey(
          type: CalibrationMasterType.flat,
          gain: h.gain ?? r?.gain,
          offset: h.offset ?? r?.offset,
          binX: h.binX ?? r?.binX ?? 1,
          binY: h.binY ?? r?.binY ?? 1,
          camera: h.instrument ?? r?.cameraId,
          readMode: h.readMode ?? r?.readoutMode,
          filter: h.filter ?? r?.filter,
          opticalTrainId: r?.opticalTrainId,
        ),
      ));
    }
    final rows =
        await (_db.select(_db.capturedImages)..where(
              (t) => t.frameTypeIs(FrameType.flat) & t.isAccepted.equals(true),
            ))
            .get();
    final dismissed = await _backlog.dismissedKeys();
    for (final group in await _backlog.groupFrames(rows)) {
      if (!group.buildable || dismissed.contains(group.key)) continue;
      final frames = group.frames;
      final path = frames.first.filePath;
      final h = await _header(path);
      if (h == null || h.imageSize == null) continue;
      final times = [for (final f in frames) f.capturedAt]..sort();
      final session = frames.first.sessionId;
      final profile = session == null
          ? null
          : (await _db.sessionsDao.getSessionById(session))?.profileId;
      refs.add((
        path: path,
        header: h,
        profile: profile,
        first: times.first,
        last: times.last,
        raw: group,
        setup: CalibrationKey(
          type: CalibrationMasterType.flat,
          gain: group.gain,
          offset: group.offset,
          binX: group.binX,
          binY: group.binY,
          camera: h.instrument ?? group.camera,
          readMode: h.readMode ?? group.readMode,
          filter: h.filter ?? group.filter,
          opticalTrainId: h.string('OPTTRAIN'),
        ),
      ));
    }
    return refs;
  }

  Future<FlatReference?> _find(
    CalibrationKey need,
    FrameHeader light,
    int? profile,
    DateTime date, {
    String? appliedFlat,
  }) async {
    FlatReference found(_Reference r, String path) => FlatReference(
      path: path,
      takenFrom: r.first.toUtc(),
      takenTo: r.last.toUtc(),
      lightTakenAt: date.toUtc(),
    );
    final now = DateTime.now();
    if (_inventory == null || !now.isBefore(_refresh)) {
      _refresh = now.add(const Duration(minutes: 1));
      _unavailable.clear();
      _darkHeaders.clear();
      _inventory = _load();
    }
    final options = (await _inventory!)
        .where(
          (r) =>
              (profile == null || r.profile == null || profile == r.profile) &&
              need.coveredBy(r.setup, CoverRule.lights) &&
              _sameGrid(light, r.header),
        )
        .toList();
    if (appliedFlat != null) {
      // Some writers record only the basename. A unique match is enough to
      // train residuals on an already-flat-corrected image.
      final masters = options.where((r) => r.raw == null);
      final exact = masters
          .where((r) => p.equals(r.path, appliedFlat))
          .firstOrNull;
      if (exact != null && await File(exact.path).exists()) {
        return found(exact, exact.path);
      }
      final name = p.posix.basename(appliedFlat.replaceAll(r'\', '/'));
      final matches = masters.where((r) => p.basename(r.path) == name).toList();
      if (matches.length == 1 && await File(matches.single.path).exists()) {
        return found(matches.single, matches.single.path);
      }
      return null;
    }
    int distance(_Reference r) {
      if (date.isBefore(r.first)) {
        return r.first.difference(date).inMicroseconds;
      }
      if (date.isAfter(r.last)) return date.difference(r.last).inMicroseconds;
      return 0;
    }

    // A master dated inside a raw set represents the same capture window.
    // Keep the set available if the registered master's file disappeared.
    final rawSets = options.where((r) => r.raw != null).toList();
    final distances = {for (final r in options) r.path: distance(r)};
    for (final master in options.where((r) => r.raw == null)) {
      for (final raw in rawSets) {
        if (!master.first.isBefore(raw.first) &&
            !master.first.isAfter(raw.last) &&
            distance(raw) < distances[master.path]!) {
          distances[master.path] = distance(raw);
        }
      }
    }
    options.sort((a, b) {
      final order = distances[a.path]!.compareTo(distances[b.path]!);
      if (order != 0) return order;
      if ((a.raw == null) != (b.raw == null)) return a.raw == null ? -1 : 1;
      return a.path.compareTo(b.path);
    });
    for (final option in options) {
      final raw = option.raw;
      if (raw == null) {
        if (await File(option.path).exists()) return found(option, option.path);
        continue;
      }
      final key = '${raw.key}:${raw.frames.map((f) => f.id).join(",")}';
      if (_unavailable.contains(key)) continue;
      try {
        final path = await _builds.putIfAbsent(
          key,
          () async => (await _backlog.build(raw)).outputPath,
        );
        // The master is built now; the flats in it are the set's.
        if (await File(path).exists()) return found(option, path);
      } catch (e) {
        Log.warning(
          'Raw flats for ${raw.night} could not supply a reference: $e',
          source: 'Temporal Flats',
        );
      }
      _unavailable.add(key);
      _builds.remove(key)?.ignore();
    }
    return null;
  }
}
