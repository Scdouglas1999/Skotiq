import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

import 'post_session_integration_service_test.dart' show FakePostSessionSeam;

/// Every flat pick (the Darkroom's, the live calibration's and the backlog's
/// cover check) matches a light's filter by [sameFilterAndBandwidth]: any
/// spelling of the filter, never another bandwidth of its band.
void main() {
  late SkotiqDatabase db;
  late FlatLibraryDao flatDao;

  setUp(() async {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    flatDao = FlatLibraryDao(db);
    await flatDao.addEntry(
      filePath: '/flats/halpha_3nm.fits',
      filter: 'H-alpha 3nm',
      gain: 100,
      offset: 10,
      temperature: -10,
      createdAt: DateTime.utc(2026, 6, 1),
    );
    await flatDao.addEntry(
      filePath: '/flats/ha_7nm_newer.fits',
      filter: 'Ha 7nm',
      gain: 100,
      offset: 10,
      temperature: -10,
      createdAt: DateTime.utc(2026, 6, 6),
    );
  });

  tearDown(() => db.close());

  test('the Darkroom gives Ha 3nm lights the 3nm flat, not the newer 7nm '
      'one', () async {
    final match =
        await CalibrationLibraryService(
          db: db,
          flatLibraryDao: flatDao,
          tagsDao: CalibrationTagsDao(db),
        ).match(
          const LightFrameContext(
            gain: 100,
            offset: 10,
            exposureSeconds: 180,
            temperature: -10,
            filter: 'Ha 3nm',
          ),
          includeRemote: false,
        );

    expect(match.flat?.record.filePath, '/flats/halpha_3nm.fits');
  });

  test('live calibration takes a flat of another spelling of the light\'s '
      'filter, and no other bandwidth', () async {
    final flats = FlatLibraryService(dao: flatDao, seam: FakePostSessionSeam());

    final live = await flats.findLiveFlat(
      filter: 'Ha 3nm',
      gain: 100,
      offset: 10,
      temperature: -10,
    );
    final none = await flats.findLiveFlat(
      filter: 'Ha 5nm',
      gain: 100,
      offset: 10,
      temperature: -10,
    );

    expect(live?.filePath, '/flats/halpha_3nm.fits');
    expect(none, isNull);
  });
}
