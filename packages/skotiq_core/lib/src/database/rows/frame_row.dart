import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../models/imaging/frame_grade.dart';
import '../../models/imaging/gain_kind.dart';
import '../../models/imaging/imaging_models.dart'
    show FrameType, frameFileFormatOf;
import '../database.dart' show CapturedImagesCompanion;

/// One `captured_images` row as a capture writes it: a manual frame, a run's
/// frame and a flat wizard flat. A field left null is a column the capture
/// did not read.
class FrameRow {
  const FrameRow({
    required this.filePath,
    required this.frameType,
    required this.exposureDuration,
    required this.capturedAt,
    this.fileSize,
    this.sessionId,
    this.targetId,
    this.gain,
    this.gainKind,
    this.offset,
    this.binX,
    this.binY,
    this.filter,
    this.sensorTemp,
    this.coolerPower,
    this.hfr,
    this.starCount,
    this.background,
    this.noise,
    this.qualityScore,
    this.eccentricity,
    this.guidingRmsRa,
    this.guidingRmsDec,
    this.guidingRmsTotal,
    this.mountRa,
    this.mountDec,
    this.mountAltitude,
    this.mountAzimuth,
    this.pierSide,
    this.focuserPosition,
    this.focuserTemp,
    this.rotatorAngle,
    this.isAccepted = true,
    this.rejectionReason,
    this.producingNodeId,
    this.producingRunId,
    this.runtimeGrade,
  });

  /// Empty for a frame whose file path is not known yet.
  final String filePath;
  final int? fileSize;
  final int? sessionId;

  /// A `targets.id`.
  final int? targetId;
  final FrameType frameType;
  final double exposureDuration;
  final DateTime capturedAt;
  final int? gain;
  final GainKind? gainKind;
  final int? offset;
  final int? binX;
  final int? binY;
  final String? filter;
  final double? sensorTemp;
  final double? coolerPower;
  final double? hfr;
  final int? starCount;
  final double? background;
  final double? noise;
  final double? qualityScore;
  final double? eccentricity;
  final double? guidingRmsRa;
  final double? guidingRmsDec;
  final double? guidingRmsTotal;

  /// Right ascension in hours.
  final double? mountRa;
  final double? mountDec;
  final double? mountAltitude;
  final double? mountAzimuth;

  /// `'East'` or `'West'`.
  final String? pierSide;
  final int? focuserPosition;
  final double? focuserTemp;
  final double? rotatorAngle;
  final bool isAccepted;
  final String? rejectionReason;
  final String? producingNodeId;
  final String? producingRunId;
  final FrameGrade? runtimeGrade;

  String get fileName => filePath.isEmpty ? '' : p.basename(filePath);

  String get fileFormat => frameFileFormatOf(filePath).recordName;

  FrameRow withFileSize(int? size) => FrameRow(
    filePath: filePath,
    frameType: frameType,
    exposureDuration: exposureDuration,
    capturedAt: capturedAt,
    fileSize: size,
    sessionId: sessionId,
    targetId: targetId,
    gain: gain,
    gainKind: gainKind,
    offset: offset,
    binX: binX,
    binY: binY,
    filter: filter,
    sensorTemp: sensorTemp,
    coolerPower: coolerPower,
    hfr: hfr,
    starCount: starCount,
    background: background,
    noise: noise,
    qualityScore: qualityScore,
    eccentricity: eccentricity,
    guidingRmsRa: guidingRmsRa,
    guidingRmsDec: guidingRmsDec,
    guidingRmsTotal: guidingRmsTotal,
    mountRa: mountRa,
    mountDec: mountDec,
    mountAltitude: mountAltitude,
    mountAzimuth: mountAzimuth,
    pierSide: pierSide,
    focuserPosition: focuserPosition,
    focuserTemp: focuserTemp,
    rotatorAngle: rotatorAngle,
    isAccepted: isAccepted,
    rejectionReason: rejectionReason,
    producingNodeId: producingNodeId,
    producingRunId: producingRunId,
    runtimeGrade: runtimeGrade,
  );

  /// The row as an insert. `created_at` takes the table's default, and no
  /// thumbnail path is set.
  CapturedImagesCompanion toCompanion() => CapturedImagesCompanion.insert(
    filePath: filePath,
    fileName: fileName,
    fileFormat: Value(fileFormat),
    fileSize: Value(fileSize),
    sessionId: Value(sessionId),
    targetId: Value(targetId),
    frameType: Value(frameType.record),
    exposureDuration: exposureDuration,
    gain: Value(gain),
    gainKind: Value(gainKind?.recordName),
    offset: Value(offset),
    binX: Value(binX ?? 1),
    binY: Value(binY ?? 1),
    filter: Value(filter),
    sensorTemp: Value(sensorTemp),
    coolerPower: Value(coolerPower),
    hfr: Value(hfr),
    starCount: Value(starCount),
    background: Value(background),
    noise: Value(noise),
    qualityScore: Value(qualityScore),
    eccentricity: Value(eccentricity),
    guidingRmsRa: Value(guidingRmsRa),
    guidingRmsDec: Value(guidingRmsDec),
    guidingRmsTotal: Value(guidingRmsTotal),
    mountRa: Value(mountRa),
    mountDec: Value(mountDec),
    mountAltitude: Value(mountAltitude),
    mountAzimuth: Value(mountAzimuth),
    pierSide: Value(pierSide),
    focuserPosition: Value(focuserPosition),
    focuserTemp: Value(focuserTemp),
    rotatorAngle: Value(rotatorAngle),
    capturedAt: capturedAt,
    isAccepted: Value(isAccepted),
    rejectionReason: Value(rejectionReason),
    producingNodeId: Value(producingNodeId),
    producingRunId: Value(producingRunId),
    runtimeGrade: Value(runtimeGrade?.recordName),
  );
}
