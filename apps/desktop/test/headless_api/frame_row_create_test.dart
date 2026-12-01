// The host stores a frame a linked client posts with every column the client's
// own insert of that frame would write.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/handlers/session_handlers.dart';

import 'handler_test_helpers.dart';

/// A frame with every column a capture can write set; its session and target
/// are left out, as this database holds neither.
FrameRow _fullRow() => FrameRow(
  filePath: '/frames/M42_Ha_0007.fits',
  frameType: FrameType.light,
  exposureDuration: 300,
  capturedAt: DateTime.utc(2026, 11, 30, 3, 4, 5),
  fileSize: 52428800,
  gain: 800,
  gainKind: GainKind.iso,
  offset: 30,
  binX: 2,
  binY: 2,
  filter: 'Ha',
  sensorTemp: -10.2,
  coolerPower: 41,
  hfr: 2.31,
  starCount: 812,
  background: 1200.5,
  noise: 14.2,
  qualityScore: 77.5,
  eccentricity: 0.42,
  guidingRmsRa: 0.4,
  guidingRmsDec: 0.3,
  guidingRmsTotal: 0.5,
  mountRa: 5.59,
  mountDec: -5.39,
  mountAltitude: 41.2,
  mountAzimuth: 171.4,
  pierSide: 'West',
  focuserPosition: 6620,
  focuserTemp: 3.5,
  rotatorAngle: 91.0,
  isAccepted: false,
  rejectionReason: 'HFR too high',
  producingNodeId: 'node-7',
  producingRunId: 'run-2',
  runtimeGrade: FrameGrade.reject,
);

void main() {
  test('a posted frame is stored with every column of its insert', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final row = _fullRow();

    final response = await translateHandlerErrors(
      SessionHandlers(container).handleCreateImage(
        Request(
          'POST',
          Uri.parse('http://localhost/api/images'),
          body: jsonEncode(frameRowToWire(row)),
        ),
      ),
    );
    expect(response.statusCode, HttpStatus.ok);

    final stored = await db.select(db.capturedImages).getSingle();
    final local = await db
        .into(db.capturedImages)
        .insertReturning(row.toCompanion());
    Map<String, dynamic> columns(DbCapturedImage image) => image.toJson()
      ..remove('id')
      ..remove('createdAt');
    expect(columns(stored), columns(local));
  });
}
