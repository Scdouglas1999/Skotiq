import 'package:drift/drift.dart';
import 'package:skotiq_remote_protocol/codec.dart';

import '../daos/images_dao.dart' show ProducingNodeThumbnail;
import '../database.dart' show ImagingSession;

/// How a database row crosses the link between a host and its clients: the
/// row's generated drift codec, with instants as wire times. Host and client
/// ship together, so a column added to the table crosses without another edit.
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

T _readRow<T>(String row, T Function() read) {
  try {
    return read();
  } on TypeError catch (error) {
    throw FormatException('Not a $row row: $error');
  }
}
