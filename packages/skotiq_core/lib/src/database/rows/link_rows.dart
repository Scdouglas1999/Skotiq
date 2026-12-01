import 'package:drift/drift.dart';
import 'package:skotiq_remote_protocol/codec.dart';

import '../../models/imaging/frame_grade.dart';
import '../../models/imaging/gain_kind.dart';
import '../../models/imaging/imaging_models.dart' show FrameType;
import '../daos/images_dao.dart' show ProducingNodeThumbnail;
import '../database.dart' show ImagingSession;
import 'frame_row.dart';

/// How a session row crosses the link between a host and its clients: the
/// row's generated drift codec, with instants as wire times. Host and client
/// ship together, so a column added to the table crosses with no edit here.
/// Captured-image rows keep drift's default codec, with instants in
/// milliseconds since the epoch, which the web dashboard also reads.
const ValueSerializer linkRowSerializer = _LinkRowSerializer();

final class _LinkRowSerializer extends ValueSerializer {
  const _LinkRowSerializer();

  static const ValueSerializer _defaults = ValueSerializer.defaults();

  @override
  dynamic toJson<T>(T value) =>
      value is DateTime ? value.toWireTime() : _defaults.toJson<T>(value);

  @override
  T fromJson<T>(dynamic json) {
    if (json != null && <T>[] is List<DateTime?>) {
      final instant = json is String ? tryParseWireTime(json) : null;
      if (instant == null) {
        throw FormatException('$json is not a wire time');
      }
      return instant as T;
    }
    return _defaults.fromJson<T>(json);
  }
}

/// A `/api/sessions` row. The host adds its derived figures beside these
/// columns.
Map<String, dynamic> imagingSessionToWire(ImagingSession session) =>
    session.toJson(serializer: linkRowSerializer);

/// Reads a `/api/sessions` row; throws [FormatException] for a row missing a
/// column or holding a value of the wrong type.
ImagingSession imagingSessionFromWire(Map<String, dynamic> json) =>
    _readRow('session', () {
      return ImagingSession.fromJson(json, serializer: linkRowSerializer);
    });

/// A frame of one run node as `/api/images?producingNodeId=` lists it.
Map<String, dynamic> producingThumbnailToWire(ProducingNodeThumbnail thumb) => {
  'id': thumb.id,
  'filePath': thumb.filePath,
  'fileName': thumb.fileName,
  'filter': thumb.filter,
  'frameType': thumb.frameType,
  'hfr': thumb.hfr,
  'eccentricity': thumb.eccentricity,
  'fwhm': thumb.fwhm,
  'starCount': thumb.starCount,
  'exposureDuration': thumb.exposureDuration,
  'capturedAt': thumb.capturedAt.millisecondsSinceEpoch,
  'isAccepted': thumb.isAccepted,
  'rejectionReason': thumb.rejectionReason,
  'runtimeGrade': thumb.runtimeGrade,
  'producingNodeId': thumb.producingNodeId,
  'producingRunId': thumb.producingRunId,
};

/// Reads a [producingThumbnailToWire] row; throws [FormatException] for a
/// row missing a field or holding a value of the wrong type.
ProducingNodeThumbnail producingThumbnailFromWire(Map<String, dynamic> json) =>
    _readRow('producing-node frame', () {
      const read = ValueSerializer.defaults();
      return ProducingNodeThumbnail(
        id: read.fromJson<int>(json['id']),
        filePath: read.fromJson<String>(json['filePath']),
        fileName: read.fromJson<String>(json['fileName']),
        filter: read.fromJson<String?>(json['filter']),
        frameType: read.fromJson<String>(json['frameType']),
        hfr: read.fromJson<double?>(json['hfr']),
        eccentricity: read.fromJson<double?>(json['eccentricity']),
        fwhm: read.fromJson<double?>(json['fwhm']),
        starCount: read.fromJson<int?>(json['starCount']),
        exposureDuration: read.fromJson<double>(json['exposureDuration']),
        capturedAt: read.fromJson<DateTime>(json['capturedAt']),
        isAccepted: read.fromJson<bool>(json['isAccepted']),
        rejectionReason: read.fromJson<String?>(json['rejectionReason']),
        runtimeGrade: read.fromJson<String?>(json['runtimeGrade']),
        producingNodeId: read.fromJson<String>(json['producingNodeId']),
        producingRunId: read.fromJson<String?>(json['producingRunId']),
      );
    });

/// A frame a client records on its host (`POST /api/images`): every column
/// the client's own insert of [row] would write, by its drift JSON key.
Map<String, dynamic> frameRowToWire(FrameRow row) => {
  'filePath': row.filePath,
  'fileSize': row.fileSize,
  'sessionId': row.sessionId,
  'targetId': row.targetId,
  'frameType': row.frameType.record,
  'exposureDuration': row.exposureDuration,
  'capturedAt': row.capturedAt.millisecondsSinceEpoch,
  'gain': row.gain,
  'gainKind': row.gainKind?.recordName,
  'offset': row.offset,
  'binX': row.binX,
  'binY': row.binY,
  'filter': row.filter,
  'sensorTemp': row.sensorTemp,
  'coolerPower': row.coolerPower,
  'hfr': row.hfr,
  'starCount': row.starCount,
  'background': row.background,
  'noise': row.noise,
  'qualityScore': row.qualityScore,
  'eccentricity': row.eccentricity,
  'guidingRmsRa': row.guidingRmsRa,
  'guidingRmsDec': row.guidingRmsDec,
  'guidingRmsTotal': row.guidingRmsTotal,
  'mountRa': row.mountRa,
  'mountDec': row.mountDec,
  'mountAltitude': row.mountAltitude,
  'mountAzimuth': row.mountAzimuth,
  'pierSide': row.pierSide,
  'focuserPosition': row.focuserPosition,
  'focuserTemp': row.focuserTemp,
  'rotatorAngle': row.rotatorAngle,
  'isAccepted': row.isAccepted,
  'rejectionReason': row.rejectionReason,
  'producingNodeId': row.producingNodeId,
  'producingRunId': row.producingRunId,
  'runtimeGrade': row.runtimeGrade?.recordName,
};

/// Reads a [frameRowToWire] body; throws [FormatException] for a body missing
/// a field, holding a value of the wrong type, or naming no frame type, gain
/// kind or grade this build knows.
FrameRow frameRowFromWire(Map<String, dynamic> json) => _readRow('frame', () {
  const read = ValueSerializer.defaults();
  T? named<T>(String key, T? Function(String) byRecord) {
    final record = read.fromJson<String?>(json[key]);
    if (record == null) return null;
    return byRecord(record) ??
        (throw FormatException('frame.$key "$record" is not known'));
  }

  return FrameRow(
    filePath: read.fromJson<String>(json['filePath']),
    fileSize: read.fromJson<int?>(json['fileSize']),
    sessionId: read.fromJson<int?>(json['sessionId']),
    targetId: read.fromJson<int?>(json['targetId']),
    frameType: named('frameType', FrameType.fromRecord)!,
    exposureDuration: read.fromJson<double>(json['exposureDuration']),
    capturedAt: DateTime.fromMillisecondsSinceEpoch(
      read.fromJson<int>(json['capturedAt']),
      isUtc: true,
    ),
    gain: read.fromJson<int?>(json['gain']),
    gainKind: named(
      'gainKind',
      (record) => GainKind.values
          .where((kind) => kind.recordName == record)
          .firstOrNull,
    ),
    offset: read.fromJson<int?>(json['offset']),
    binX: read.fromJson<int?>(json['binX']),
    binY: read.fromJson<int?>(json['binY']),
    filter: read.fromJson<String?>(json['filter']),
    sensorTemp: read.fromJson<double?>(json['sensorTemp']),
    coolerPower: read.fromJson<double?>(json['coolerPower']),
    hfr: read.fromJson<double?>(json['hfr']),
    starCount: read.fromJson<int?>(json['starCount']),
    background: read.fromJson<double?>(json['background']),
    noise: read.fromJson<double?>(json['noise']),
    qualityScore: read.fromJson<double?>(json['qualityScore']),
    eccentricity: read.fromJson<double?>(json['eccentricity']),
    guidingRmsRa: read.fromJson<double?>(json['guidingRmsRa']),
    guidingRmsDec: read.fromJson<double?>(json['guidingRmsDec']),
    guidingRmsTotal: read.fromJson<double?>(json['guidingRmsTotal']),
    mountRa: read.fromJson<double?>(json['mountRa']),
    mountDec: read.fromJson<double?>(json['mountDec']),
    mountAltitude: read.fromJson<double?>(json['mountAltitude']),
    mountAzimuth: read.fromJson<double?>(json['mountAzimuth']),
    pierSide: read.fromJson<String?>(json['pierSide']),
    focuserPosition: read.fromJson<int?>(json['focuserPosition']),
    focuserTemp: read.fromJson<double?>(json['focuserTemp']),
    rotatorAngle: read.fromJson<double?>(json['rotatorAngle']),
    isAccepted: read.fromJson<bool>(json['isAccepted']),
    rejectionReason: read.fromJson<String?>(json['rejectionReason']),
    producingNodeId: read.fromJson<String?>(json['producingNodeId']),
    producingRunId: read.fromJson<String?>(json['producingRunId']),
    runtimeGrade: named('runtimeGrade', FrameGrade.fromRecord),
  );
});

T _readRow<T>(String row, T Function() read) {
  try {
    return read();
  } on TypeError catch (error) {
    throw FormatException('Not a $row row: $error');
  }
}
