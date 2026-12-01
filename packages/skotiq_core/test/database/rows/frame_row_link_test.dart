// A frame a linked client records lands on its host with every column the
// client's own insert of it would write: the client posts the frame through
// the frame-row link codec and the host reads it back through the same codec.

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/backend/network_backend.dart';
import 'package:skotiq_core/src/backend/remote_host.dart';
import 'package:skotiq_core/src/backend/network_backend/host_data/remote_imaging_records.dart';
import 'package:skotiq_core/src/database/daos/images_dao.dart'
    show ProducingNodeThumbnail;
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/database/rows/frame_row.dart';
import 'package:skotiq_core/src/database/rows/link_rows.dart';
import 'package:skotiq_core/src/models/imaging/frame_grade.dart';
import 'package:skotiq_core/src/models/imaging/gain_kind.dart';
import 'package:skotiq_core/src/models/imaging/imaging_models.dart';

import '../../fakes/fake_network_client.dart';

/// A frame with every column a capture can write set.
FrameRow _fullRow() => FrameRow(
  filePath: '/frames/M42_Ha_0007.fits',
  frameType: FrameType.light,
  exposureDuration: 300,
  capturedAt: DateTime.utc(2026, 11, 30, 3, 4, 5),
  fileSize: 52428800,
  sessionId: 3,
  targetId: 9,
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

/// The columns an insert of [row] writes, by column name, with their values.
Map<String, Object?> _insertedColumns(FrameRow row) => {
  for (final entry in row.toCompanion().toColumns(false).entries)
    entry.key: (entry.value as Variable).value,
};

/// Columns a capture never writes: the database's own, and those set after
/// the frame is recorded (its plate solve, sidecar thumbnail, measured FWHM,
/// atlas fold).
const _afterCaptureColumns = {
  'id',
  'created_at',
  'is_plate_solved',
  'solved_ra',
  'solved_dec',
  'solved_rotation',
  'solved_pixel_scale',
  'solved_cd1_1',
  'solved_cd1_2',
  'solved_cd2_1',
  'solved_cd2_2',
  'solved_sip',
  'plate_solve_failed_at',
  'thumbnail_path',
  'atlas_folded_at',
  'fwhm',
};

void main() {
  test('every captured_images column is written by a capture or named as '
      'set after it', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final tableColumns = db.capturedImages.$columns.map((c) => c.$name).toSet();
    final inserted = _insertedColumns(_fullRow());
    expect(
      [
        for (final e in inserted.entries)
          if (e.value == null) e.key,
      ],
      isEmpty,
      reason: 'the fixture sets every column a capture writes',
    );
    final captured = inserted.keys.toSet();
    expect(
      tableColumns.difference(captured).difference(_afterCaptureColumns),
      isEmpty,
      reason:
          'a new column must be written by FrameRow and frameRowToWire, '
          'or named here as set after the capture',
    );
  });

  test('a linked client posts every column its own insert writes', () async {
    final fake = FakeNetworkClient();
    final backend = NetworkBackend(
      serverHost: '127.0.0.1',
      serverPort: 8080,
      httpClient: fake,
      autoConnectWebSocket: false,
    );
    addTearDown(backend.dispose);
    fake.setResponse(
      '/api/images',
      method: 'POST',
      body: '{"status": "created", "id": 7}',
    );

    final row = _fullRow();
    expect(
      await RemoteImagingRecords(
        backend.remoteHost!.imagingRecords,
      ).createImage(row),
      7,
    );

    final body = jsonDecode(fake.requests.single.body!) as Map<String, dynamic>;
    expect(_insertedColumns(frameRowFromWire(body)), _insertedColumns(row));
  });

  test('the host refuses a frame body it cannot read', () {
    final body = frameRowToWire(_fullRow());
    expect(
      () => frameRowFromWire({...body}..remove('capturedAt')),
      throwsFormatException,
    );
    expect(
      () => frameRowFromWire({...body, 'gainKind': 'speed'}),
      throwsFormatException,
    );
    expect(
      () => frameRowFromWire({...body, 'frameType': 'portrait'}),
      throwsFormatException,
    );
  });

  test('a run node\'s frame list carries each frame\'s measured FWHM', () {
    final thumb = ProducingNodeThumbnail(
      id: 4,
      filePath: '/frames/a.fits',
      fileName: 'a.fits',
      filter: 'L',
      frameType: 'light',
      hfr: 2.0,
      eccentricity: 0.3,
      fwhm: 3.7,
      starCount: 120,
      exposureDuration: 60,
      capturedAt: DateTime.utc(2026, 11, 30, 1),
      isAccepted: true,
      rejectionReason: null,
      runtimeGrade: 'keep',
      producingNodeId: 'node-1',
      producingRunId: 'run-1',
    );
    final read = producingThumbnailFromWire(producingThumbnailToWire(thumb));
    expect(read.fwhm, 3.7);
    expect(read.capturedAt.isAtSameMomentAs(thumb.capturedAt), isTrue);
    expect(read.producingNodeId, 'node-1');
  });
}
