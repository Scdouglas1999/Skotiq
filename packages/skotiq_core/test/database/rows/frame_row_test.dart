// A run's frame row and a manual or flat wizard frame row are one column
// list: the same FrameRow written through either insert reads back the same.

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/daos/images_dao.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/database/rows/frame_row.dart';
import 'package:skotiq_core/src/models/imaging/frame_grade.dart';
import 'package:skotiq_core/src/models/imaging/gain_kind.dart';
import 'package:skotiq_core/src/models/imaging/imaging_models.dart';

FrameRow _row(String path) => FrameRow(
  filePath: path,
  frameType: FrameType.dark,
  exposureDuration: 120.5,
  capturedAt: DateTime.utc(2026, 11, 30, 3, 4, 5),
  sessionId: null,
  targetId: null,
  gain: 139,
  gainKind: GainKind.iso,
  offset: 21,
  binX: 2,
  binY: 2,
  filter: 'Ha 7nm',
  sensorTemp: -10.2,
  coolerPower: 41,
  hfr: 2.31,
  starCount: 812,
  qualityScore: 77.5,
  eccentricity: 0.42,
  guidingRmsRa: 2.1,
  guidingRmsDec: 1.9,
  guidingRmsTotal: 2.83,
  mountRa: 5.59,
  mountDec: -5.39,
  mountAltitude: 41.2,
  mountAzimuth: 171.4,
  pierSide: 'West',
  focuserPosition: 6620,
  focuserTemp: 3.5,
  rotatorAngle: 91.0,
  isAccepted: false,
  rejectionReason: 'HFR above limit',
  producingNodeId: 'node-1',
  producingRunId: '7',
  runtimeGrade: FrameGrade.reject,
);

Map<String, Object?> _columns(DbCapturedImage image) {
  final json = image.toJson()
    ..remove('id')
    ..remove('createdAt')
    ..remove('thumbnailPath')
    ..remove('filePath')
    ..remove('fileName');
  return json;
}

void main() {
  late SkotiqDatabase db;
  late ImagesDao dao;

  setUp(() {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    dao = ImagesDao(db);
  });
  tearDown(() => db.close());

  test('a frame row reads back the same through either insert', () async {
    final run = await dao.insertFrame(_row('/frames/run.fits'));
    final manual = await dao.createImage(
      _row('/frames/manual.fits').toCompanion(),
    );
    final a = await dao.getImageById(run);
    final b = await dao.getImageById(manual);
    expect(_columns(a!), _columns(b!));
    expect(a.fileName, 'run.fits');
    expect(b.fileName, 'manual.fits');
    expect(a.pierSide, 'West');
    expect(a.guidingRmsTotal, 2.83);
    expect(a.runtimeGrade, 'reject');
    expect(a.gainKind, 'iso');
    expect(
      a.capturedAt.isAtSameMomentAs(DateTime.utc(2026, 11, 30, 3, 4, 5)),
      isTrue,
    );
  });
}
