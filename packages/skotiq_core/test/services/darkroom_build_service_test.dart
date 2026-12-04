import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' show RustLib, RustLibApi;
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/services/calibration/calibration_frame_groups.dart';
import 'package:skotiq_core/src/services/frame_header.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_core/src/database/daos/calibration_tags_dao.dart';
import 'package:skotiq_core/src/database/daos/flat_library_dao.dart';
import 'package:skotiq_core/src/database/daos/integrated_masters_dao.dart';
import 'package:skotiq_core/src/database/daos/recipes_dao.dart';
import 'package:skotiq_core/src/models/darkroom/recipe.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/services/calibration_library_service.dart';
import 'package:skotiq_core/src/database/daos/dark_library_dao.dart';
import 'package:skotiq_core/src/services/darkroom_build_service.dart';
import 'package:skotiq_core/src/models/calibration/dark_library_match_tolerances.dart';

import '../harness/args_fixture.dart';
import '../harness/reply_fixture.dart';
import 'darkroom_fake_native.dart';

DbCapturedImage _image(
  int id,
  String filter,
  DateTime at, {
  double? temp,
  String path = '/x.fits',
  double quality = 50,
}) => DbCapturedImage(
  id: id,
  filePath: path,
  fileName: 'f$id.fits',
  fileFormat: 'fits',
  frameType: 'light',
  exposureDuration: 120,
  gain: 100,
  offset: 50,
  binX: 1,
  binY: 1,
  filter: filter,
  sensorTemp: temp,
  capturedAt: at,
  qualityScore: quality,
  isPlateSolved: false,
  createdAt: at,
  isAccepted: true,
);

class _RecordingCancel extends Mock implements RustLibApi {
  _RecordingCancel(this.cancels);
  final List<Map<String, dynamic>> cancels;

  @override
  Future<String> crateApiPostSessionEntrypointsApiPostSessionCancel({
    required String argsJson,
  }) async {
    cancels.add(jsonDecode(argsJson) as Map<String, dynamic>);
    return jsonEncode(replyFixture('post_session_cancel'));
  }
}

void main() {
  late SkotiqDatabase db;
  late Directory folder;
  late FakeDarkroomNative native;
  late DarkroomBuildService service;
  late DarkroomBuildPlan plan;
  late Map<String, String> paths;

  DarkroomBuildService makeService({
    Future<DarkroomProcessingOptions> Function()? processingSettings,
    Future<String?> Function(String, {String? filter})? findTemporalFlat,
  }) => DarkroomBuildService(
    library: CalibrationLibraryService(
      db: db,
      flatLibraryDao: FlatLibraryDao(db),
      tagsDao: CalibrationTagsDao(db),
    ),
    masters: IntegratedMastersDao(db),
    readHeader: (_) async => FrameHeader({
      'INSTRUME': 'ZWO ASI2600MM Pro',
      'TELESCOP': 'RedCat 51',
      'NAXIS1': 100,
      'NAXIS2': 80,
    }),
    operation: native.call,
    processingSettings: processingSettings,
    findTemporalFlat: findTemporalFlat,
  );

  setUp(() async {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    folder = await Directory.systemTemp.createTemp('skotiq-guided-');
    paths = {};
    final groups = <Map<String, dynamic>>[];
    var id = 0;
    for (final f in ['B', 'L', 'R']) {
      final lights = <Map<String, dynamic>>[];
      for (var i = 0; i < 2; i++) {
        final file = File('${folder.path}/${f}_$i.fits');
        await file.writeAsString('raw input');
        paths['$f$i'] = file.path;
        final dbId = await db.imagesDao.createImage(
          CapturedImagesCompanion.insert(
            filePath: file.path,
            fileName: '${f}_$i.fits',
            exposureDuration: 90,
            capturedAt: DateTime(2026, 10, 22, 23),
            filter: Value(f),
          ),
        );
        lights.add({
          'id': dbId,
          'path': file.path,
          'exposureSec': 90.0,
          'side': i == 0 ? 'West' : 'East',
        });
        id++;
      }
      groups.add({
        'label': 'Night of 2026-10-22 · $f',
        'filter': f,
        'calibration': <String, dynamic>{},
        'lights': lights,
      });
    }
    expect(id, 6);
    plan = DarkroomBuildPlan.fromJson({
      'version': 1,
      'target': 'NGC891',
      'groups': groups,
      'referencePath': paths['L0'],
      'minOverlap': .95,
      'maxEccentricity': .65,
    });
    native = FakeDarkroomNative(paths);
    service = makeService();
  });

  test(
    'Temporal Flats resolves automatic references and keeps explicit calibration choices',
    () async {
      expect(plan.processing.temporalFlats, isFalse);
      final nearest = File('${folder.path}/nearest.fits')
        ..writeAsStringSync('reference');
      final pinned = File('${folder.path}/pinned.fits')
        ..writeAsStringSync('pinned');
      final lookedUp = <String>[];
      final run = makeService(
        findTemporalFlat: (path, {filter}) async {
          lookedUp.add(filter!);
          return filter == 'R' ? null : nearest.path;
        },
      );
      final enabled = DarkroomBuildPlan.fromJson({
        ...plan.toJson(),
        'processing': plan.processing.copyWith(temporalFlats: true).toJson(),
        'groups': [
          for (final g in plan.groups)
            {
              ...g.toJson(),
              'autoFlat': g.filter != 'L',
              'calibration': {
                ...g.calibration,
                if (g.filter != 'B') 'flat': pinned.path,
              },
            },
        ],
      });
      await run.run(
        enabled,
        Directory('${folder.path}/temporal'),
        accepted: await run.previewRegistration(enabled),
      );
      expect(lookedUp, ['B', 'R']);
      final requests = native.requests.where((r) => r['op'] == 'build');
      expect(requests.length, 3);
      for (final request in requests) {
        expect(request['temporalFlats'], true);
        final calibration = request['groups'][0]['calibration'] as Map;
        if (request['filter'] == 'B') expect(calibration['flat'], nearest.path);
        if (request['filter'] == 'L') expect(calibration['flat'], pinned.path);
        if (request['filter'] == 'R') {
          expect(calibration['flat'], pinned.path);
          expect(request['groups'][0]['temporalFlats'], false);
        }
      }
    },
  );

  test(
    'saved processing options reject unsupported scales and survive execution',
    () async {
      expect(
        () => DarkroomBuildPlan.fromJson({
          ...plan.toJson(),
          'processing': {
            'normalization': 'local',
            'drizzleScale': 5,
            'pixfrac': .9,
          },
        }),
        throwsFormatException,
      );
      final advanced = DarkroomBuildPlan.fromJson({
        ...plan.toJson(),
        'processing': {
          'normalization': 'local',
          'drizzleScale': 4,
          'pixfrac': .9,
        },
      });
      await service.run(
        advanced,
        Directory('${folder.path}/advanced'),
        accepted: await service.previewRegistration(advanced),
      );
      final request = native.requests.firstWhere((r) => r['op'] == 'build');
      expect(request['settings']['normalization']['mode'], 'local');
      expect(request['drizzle'], {'scale': 4, 'pixfrac': .9});
      final report = jsonDecode(
        await File('${folder.path}/advanced/report.json').readAsString(),
      );
      expect(report['plan']['processing']['drizzleScale'], 4);
    },
  );

  tearDown(() async {
    await db.close();
    await folder.delete(recursive: true);
  });

  test('a filter with no integrable light is reported with reasons', () {
    const e =
        '{"kind":"noSubsIntegrated","filter":"R","offered":2,"skipped":['
        '{"path":"/d/R_1.fits","group":"n1","stage":"registration","reason":"too few stars"}]}';
    expect(
      describeFilterFailure(e),
      'None of its 2 lights could be integrated (R_1.fits: too few stars).',
    );
    expect(
      describeFilterFailure(StateError('disk full')),
      'Bad state: disk full',
    );
  });

  test('a plan may pair a dark with a bias only to scale the dark', () {
    Map<String, dynamic> plan(Map<String, dynamic> calibration) => {
      'version': 1,
      'target': 'T',
      'referencePath': '/a.fits',
      'minOverlap': .95,
      'maxEccentricity': .65,
      'groups': [
        {
          'label': 'n1',
          'filter': 'L',
          'calibration': calibration,
          'lights': [
            {'id': 1, 'path': '/a.fits', 'exposureSec': 120},
          ],
        },
      ],
    };
    expect(
      () => DarkroomBuildPlan.fromJson(plan({'dark': '/d', 'bias': '/b'})),
      throwsFormatException,
    );
    expect(
      DarkroomBuildPlan.fromJson(
        plan({'dark': '/d', 'bias': '/b', 'scaleDark': true}),
      ).target,
      'T',
    );
  });

  test('integration time reads in minutes under an hour', () {
    expect(describeIntegration(105), '2 min');
    expect(describeIntegration(14160), '3.9 h');
  });

  group('observing night', () {
    test('runs from local noon to local noon', () {
      expect(observingNight(DateTime(2026, 10, 22, 20)), '2026-10-22');
      expect(observingNight(DateTime(2026, 10, 23, 2, 30)), '2026-10-22');
      expect(observingNight(DateTime(2026, 10, 23, 11, 59)), '2026-10-22');
      expect(observingNight(DateTime(2026, 10, 23, 12)), '2026-10-23');
      expect(observingNight(DateTime(2026, 11, 1, 1)), '2026-10-31');
    });
  });

  group('prepare', () {
    test(
      'keeps a night together across midnight and over small cooler drift',
      () async {
        final frames = [
          _image(1, 'L', DateTime(2026, 10, 22, 21), temp: -10.0),
          _image(2, 'L', DateTime(2026, 10, 22, 23, 50), temp: -9.2),
          _image(3, 'L', DateTime(2026, 10, 23, 0, 10), temp: -8.6),
          _image(4, 'L', DateTime(2026, 10, 23, 4), temp: -10.4),
          _image(5, 'L', DateTime(2026, 10, 23, 21), temp: -10.0),
        ];
        final groups = await service.prepare(frames);
        expect(groups, hasLength(2));
        expect(groups[0].frames.map((f) => f.id), [1, 2, 3, 4]);
        expect(groups[0].night, '2026-10-22');
        expect(groups[0].label, startsWith('Night of 2026-10-22 · L · 120 s'));
        expect(groups[1].night, '2026-10-23');
      },
    );

    // The report judges a dark by the rule that picked it: a group sends the
    // dark library's temperature tolerance with its dark, and not with a dark
    // the operator chose instead.
    test('a group sends its dark with the tolerance that picked it', () async {
      await DarkLibraryDao(db).addEntry(
        DarkLibraryCompanion.insert(
          filePath: '/darks/d120.fits',
          exposureTime: 120,
          masterDarkPath: const Value('/darks/d120.fits'),
          temperature: const Value(-7),
          gain: const Value(100),
          offset: const Value(50),
        ),
      );
      final widened = DarkroomBuildService(
        library: CalibrationLibraryService(
          db: db,
          flatLibraryDao: FlatLibraryDao(db),
          tagsDao: CalibrationTagsDao(db),
          darkTolerances: () =>
              const DarkLibraryMatchTolerances(temperatureC: 4),
        ),
        masters: IntegratedMastersDao(db),
        readHeader: (_) async => FrameHeader({}),
        operation: native.call,
      );
      final groups = await widened.prepare([
        _image(1, 'L', DateTime(2026, 10, 22, 21), temp: -10.0),
      ]);
      final calibration = groups.single.calibration;
      expect(calibration['dark'], '/darks/d120.fits');
      expect(calibration['darkTemperatureToleranceC'], 4.0);
      expectNativeReadsEveryKey(
        {'calibration': calibration},
        ['integrate_session'],
      );

      DarkroomBuildService.applyToFilter(
        groups,
        'L',
        'dark',
        '/darks/own.fits',
      );
      expect(
        groups.single.calibration.containsKey('darkTemperatureToleranceC'),
        isFalse,
      );
    });

    test('a different cooler set point is its own group', () async {
      final frames = [
        _image(1, 'L', DateTime(2026, 10, 22, 21), temp: -10.0),
        _image(2, 'L', DateTime(2026, 10, 22, 22), temp: -9.5),
        _image(3, 'L', DateTime(2026, 10, 22, 23), temp: 0.2),
        _image(4, 'L', DateTime(2026, 10, 22, 23, 30)),
      ];
      final groups = await service.prepare(frames);
      expect(groups, hasLength(2));
      expect(groups.map((g) => g.frames.length).toList()..sort(), [1, 3]);
      expect(
        groups.firstWhere((g) => g.frames.length == 3).label,
        contains('-10°C'),
      );
    });
  });

  group('flats', () {
    DarkroomBuildGroup g(
      String filter,
      String night, {
      String? flat,
      int n = 10,
    }) => DarkroomBuildGroup(
      label: '$night $filter',
      filter: filter,
      night: night,
      frames: [
        for (var i = 0; i < n; i++) _image(i, filter, DateTime(2026, 10, 22)),
      ],
      calibration: {if (flat != null) 'flat': flat},
      warnings: [],
    );

    test('a filter flat applies to its nights that have none', () {
      final groups = [
        g('L', 'n1', flat: '/flats/L_a.fits', n: 30),
        g('L', 'n2'),
        g('L', 'n3', flat: '/flats/L_b.fits', n: 5),
        g('R', 'n1'),
      ];
      DarkroomBuildService.shareFlatsWithinFilters(groups);
      expect(groups[1].calibration['flat'], '/flats/L_a.fits');
      expect(groups[1].warnings.single, contains('another night'));
      expect(groups[2].calibration['flat'], '/flats/L_b.fits');
      expect(groups[3].hasFlat, isFalse);
    });

    test('coverage warns plainly when some filters have no flats', () {
      final groups = [
        g('L', 'n1', flat: '/L.fits'),
        g('B', 'n1', flat: '/B.fits'),
        g('R', 'n1'),
        g('G', 'n1'),
      ];
      final coverage = DarkroomBuildService.flatCoverage(groups);
      expect(coverage.withFlats, ['B', 'L']);
      expect(coverage.withoutFlats, ['G', 'R']);
      expect(
        coverage.warning,
        'Flats are available for B, L, but not for G, R. '
        'Masters built without flats keep dust shadows and vignetting.',
      );
      DarkroomBuildService.applyToFilter(groups, 'R', 'flat', '/L.fits');
      expect(DarkroomBuildService.flatCoverage(groups).withoutFlats, ['G']);
    });
  });

  group('working space', () {
    DarkroomBuildService sized(int width, int height, List<String> asked) =>
        DarkroomBuildService(
          library: CalibrationLibraryService(
            db: db,
            flatLibraryDao: FlatLibraryDao(db),
            tagsDao: CalibrationTagsDao(db),
          ),
          masters: IntegratedMastersDao(db),
          readHeader: (_) async =>
              FrameHeader({'NAXIS1': width, 'NAXIS2': height}),
          operation: native.call,
          freeSpace: (directory) async {
            asked.add(directory);
            return 2 << 30;
          },
        );

    test(
      'a build whose subs fit in memory does not ask for disk space',
      () async {
        final asked = <String>[];
        final svc = sized(100, 80, asked);
        final preview = await svc.previewRegistration(plan);
        await svc.run(plan, Directory('${folder.path}/run'), accepted: preview);
        expect(asked, isEmpty);
        expect(native.built, ['B', 'L', 'R']);
      },
    );

    test('a build that cannot fit its working folder fails before any filter, '
        'naming the space needed and free', () async {
      final asked = <String>[];
      // Two 20000 x 20000 subs per filter: 3.2 GB of registered subs.
      final svc = sized(20000, 20000, asked);
      final preview = await svc.previewRegistration(plan);
      final output = Directory('${folder.path}/run');
      await expectLater(
        svc.run(plan, output, accepted: preview),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(contains('needs 3.5 GiB'), contains('2.0 GiB is free')),
          ),
        ),
      );
      expect(asked, [output.path]);
      expect(native.built, isEmpty);
    });

    test(
      '4x drizzle reserves enlarged masters even when subs fit in memory',
      () async {
        final asked = <String>[];
        final svc = sized(1400, 1100, asked);
        final enlarged = plan.withProcessing(
          const DarkroomProcessingOptions(drizzleScale: 4),
        );
        final preview = await svc.previewRegistration(enlarged);
        await expectLater(
          svc.run(enlarged, Directory('${folder.path}/run'), accepted: preview),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('needs'),
                contains('2.0 GiB is free'),
                isNot(contains('null')),
              ),
            ),
          ),
        );
        expect(asked, hasLength(1));
        expect(native.built, isEmpty);
      },
    );

    test('a build with room for its working folder runs, and asks the '
        'native side to keep the same memory budget', () async {
      final asked = <String>[];
      // 600 MB per sub, two per filter: 1.2 GB of registered subs.
      final svc = sized(15000, 10000, asked);
      final preview = await svc.previewRegistration(plan);
      await svc.run(plan, Directory('${folder.path}/run'), accepted: preview);
      expect(asked, hasLength(1));
      expect(native.built, ['B', 'L', 'R']);
      expect(
        native.requests
            .where((r) => r['op'] == 'build')
            .map((r) => r['memoryBudgetMb'])
            .toSet(),
        {darkroomSpoolMemoryBudgetMb},
      );
    });
  });

  group('framing pre-pass', () {
    test('sends limits and pier sides, then reuses known footprints', () async {
      final first = await service.previewRegistration(plan);
      final request = native.requests.single;
      expect(request['minRetainedArea'], .8);
      expect(request['minOverlap'], .95);
      expect(request['groups'][0]['lights'][0]['side'], 'West');
      expect(request.containsKey('gridSize'), isFalse);
      expect(first.frames, hasLength(6));

      final fewer = plan.withoutLights({paths['R1']!: 'Limits the crop'});
      await service.previewRegistration(fewer, previous: first);
      final again = native.requests.last;
      expect(again['gridSize'], [100, 80]);
      final lights = [
        for (final g in again['groups'] as List) ...(g['lights'] as List),
      ];
      expect(lights, hasLength(5));
      expect(lights.every((l) => l['known'] != null), isTrue);
      expect(fewer.toJson()['excluded'].single['reason'], 'Limits the crop');
    });

    test('a footprint passed back from the native reply is what the '
        'native pre-pass reads, plus the record it came in', () async {
      final reply = replyFixtureObject('registration_preview');
      final template = (reply['frames'] as List).first as Map<String, dynamic>;
      final lightPaths = [
        for (final g in plan.toJson()['groups'] as List)
          for (final l in (g as Map)['lights'] as List) (l as Map)['path'],
      ];
      final previous = DarkroomRegistrationPreview.fromJson({
        ...reply,
        'frames': [
          for (final path in lightPaths) {...template, 'path': path},
        ],
      });

      await service.previewRegistration(plan, previous: previous);

      final request = native.requests.last;
      expect(request['gridSize'], [reply['width'], reply['height']]);
      expect(
        unreadArgKeys(request, [
          'master_accumulate_op',
          'master_accumulate_registration_preview',
        ]),
        {
          for (final key in [
            'path',
            'group',
            'side',
            'overlap',
            'included',
            'reason',
          ])
            'groups[].lights[].known.$key',
        },
      );
    });

    test('the reference cannot be excluded', () {
      expect(
        () => plan.withoutLights({paths['L0']!: 'x'}),
        throwsArgumentError,
      );
    });

    test('the crop error names the limiting frames', () async {
      native.retained = .62;
      native.limiting = [
        {'path': '/data/R_0058.fits', 'group': 'n2', 'retainedWithout': .93},
        {'path': '/data/G_0012.fits', 'group': 'n3', 'retainedWithout': .7},
      ];
      final preview = await service.previewRegistration(plan);
      expect(preview.meetsMinimum, isFalse);
      await expectLater(
        service.run(plan, Directory('${folder.path}/run'), accepted: preview),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('62.0%'),
              contains('R_0058.fits (93.0% without it)'),
              contains('G_0012.fits'),
            ),
          ),
        ),
      );
      expect(native.built, isEmpty);
    });

    test('a build never starts without an accepted pre-pass', () async {
      await expectLater(
        service.run(plan, Directory('${folder.path}/run')),
        throwsA(isA<StateError>()),
      );
      expect(native.built, isEmpty);
    });
  });

  test('a framing check the operator stopped ends as a stop', () async {
    native.cancelPreview = true;
    await expectLater(
      service.previewRegistration(plan),
      throwsA(isA<DarkroomBuildStopped>()),
    );
  });

  group('run', () {
    test('stopping a running build asks the native side to cancel its run '
        'in the keys it reads', () async {
      final cancels = <Map<String, dynamic>>[];
      RustLib.initMock(api: _RecordingCancel(cancels));
      addTearDown(RustLib.dispose);
      final preview = await service.previewRegistration(plan);
      native.buildGate = Completer<void>();
      final running = service.run(
        plan,
        Directory('${folder.path}/run'),
        accepted: preview,
      );
      await native.buildStarted.future;
      final runId = native.requests.lastWhere(
        (r) => r['op'] == 'build',
      )['runId'];
      await service.stop();
      native.buildGate!.complete();
      await running.then((_) {}, onError: (_) {});

      expect(cancels, [
        {'runId': runId, 'op': 'cancel'},
      ]);
      expectNativeReadsEveryKey(cancels.single, ['post_session_cancel']);
    });

    test(
      'resume reuses finished filters, exports once and persists masters idempotently',
      () async {
        final preview = await service.previewRegistration(plan);
        final output = Directory('${folder.path}/run');
        native.cancelFilters.add('L');
        await expectLater(
          service.run(plan, output, accepted: preview),
          throwsStateError,
        );
        final saved =
            jsonDecode(await File('${output.path}/plan.json').readAsString())
                as Map;
        final resumed = DarkroomBuildPlan.fromJson(
          Map<String, dynamic>.from(saved['plan'] as Map),
        );
        final result = await service.run(resumed, output);
        expect(native.built, ['B', 'L', 'L', 'R']);
        expect(result['results'], hasLength(3));
        await service.run(resumed, output);
        expect(native.built, ['B', 'L', 'L', 'R']);
        expect(await IntegratedMastersDao(db).getAll(), hasLength(3));
        final build = native.requests.firstWhere((r) => r['op'] == 'build');
        expect(build['settings']['weighting']['formula'], 'starSignal');
        // The plan's groups go to the build whole; these ride along unread.
        expect(
          unreadArgKeys(build, [
            'master_accumulate_op',
            'master_accumulate_build',
          ]),
          {
            'groups[].groupId',
            'groups[].filter',
            'groups[].lights[].id',
            'groups[].lights[].side',
          },
        );
        final delivery = native.requests.firstWhere(
          (r) => r['op'] == 'deliverUniform',
        );
        expect(delivery['minRetainedArea'], .8);
        expect(
          await File('${output.path}/frame-audit.csv').readAsString(),
          contains('true'),
        );
      },
    );

    test(
      'resume reuses a journal written before group IDs were stored',
      () async {
        final output = Directory('${folder.path}/run');
        await service.run(
          plan,
          output,
          accepted: await service.previewRegistration(plan),
        );
        final journal = File('${output.path}/plan.json');
        final saved = jsonDecode(await journal.readAsString()) as Map;
        final savedPlan = saved['plan'] as Map<String, dynamic>;
        for (final group in savedPlan['groups'] as List) {
          (group as Map).remove('groupId');
        }
        await journal.writeAsString(jsonEncode(saved));

        final built = List.of(native.built);
        await service.run(DarkroomBuildPlan.fromJson(savedPlan), output);
        expect(native.built, built);
      },
    );

    test(
      'a journal whose plan keys are in another order resumes the same plan',
      () async {
        final output = Directory('${folder.path}/run');
        await service.run(
          plan,
          output,
          accepted: await service.previewRegistration(plan),
        );
        final journal = File('${output.path}/plan.json');
        final saved = jsonDecode(await journal.readAsString()) as Map;
        final written = saved['plan'] as Map<String, dynamic>;
        saved['plan'] = {
          for (final key in written.keys.toList().reversed)
            key: key == 'groups'
                ? [
                    for (final g in written['groups'] as List)
                      {
                        for (final k in (g as Map).keys.toList().reversed)
                          k: g[k],
                      },
                  ]
                : written[key],
        };
        await journal.writeAsString(jsonEncode(saved));

        final built = List.of(native.built);
        await service.run(plan, output);
        expect(native.built, built);
      },
    );

    test(
      'the RGB and LRGB composites register as color masters, once',
      () async {
        final groups = [
          for (final g in plan.toJson()['groups'] as List)
            Map<String, dynamic>.from(g as Map),
        ];
        final green = File('${folder.path}/G_0.fits');
        await green.writeAsString('raw input');
        final greenId = await db.imagesDao.createImage(
          CapturedImagesCompanion.insert(
            filePath: green.path,
            fileName: 'G_0.fits',
            exposureDuration: 90,
            capturedAt: DateTime(2026, 10, 22, 23),
            filter: const Value('G'),
          ),
        );
        groups.add({
          'label': 'Night of 2026-10-22 · G',
          'filter': 'G',
          'calibration': <String, dynamic>{},
          'lights': [
            {
              'id': greenId,
              'path': green.path,
              'exposureSec': 90.0,
              'side': 'West',
            },
          ],
        });
        final lrgb = DarkroomBuildPlan.fromJson({
          ...plan.toJson(),
          'groups': groups,
        });
        final preview = await service.previewRegistration(lrgb);
        final output = Directory('${folder.path}/run');
        await service.run(lrgb, output, accepted: preview);
        await service.run(lrgb, output);

        final all = await IntegratedMastersDao(db).getAll();
        expect(all, hasLength(6), reason: 'four filters and two composites');
        final color = {
          for (final m in all)
            if (m.channels == 3) m.filter: m,
        };
        expect(color.keys, unorderedEquals(['RGB', 'LRGB']));
        final rgb = color['RGB']!;
        expect(rgb.name, 'NGC891 RGB');
        expect(rgb.masterFitsPath, endsWith('RGB_linear.fits'));
        expect(rgb.previewPngPath, endsWith('RGB_linear.png'));
        expect(rgb.width, 95);
        expect(rgb.frameCount, 3, reason: 'R, G and B each folded one');
        expect(rgb.totalIntegrationSeconds, 270);
        expect(color['LRGB']!.frameCount, 4);
        expect(jsonDecode(rgb.settingsJson)['target'], 'NGC891');
        expect(jsonDecode(rgb.statsJson)['filters'], ['B', 'G', 'R']);
      },
    );

    test(
      'a composite counts the masters the native export combined into it',
      () async {
        native.colorRoles = {'Baader_R': 'R'};
        final groups = [
          for (final g in plan.toJson()['groups'] as List)
            {
              ...Map<String, dynamic>.from(g as Map),
              if (g['filter'] == 'R') 'filter': 'Baader R',
            },
        ];
        final green = File('${folder.path}/G_0.fits');
        await green.writeAsString('raw input');
        final greenId = await db.imagesDao.createImage(
          CapturedImagesCompanion.insert(
            filePath: green.path,
            fileName: 'G_0.fits',
            exposureDuration: 90,
            capturedAt: DateTime(2026, 10, 22, 23),
            filter: const Value('G'),
          ),
        );
        groups.add({
          'label': 'Night of 2026-10-22 · G',
          'filter': 'G',
          'calibration': <String, dynamic>{},
          'lights': [
            {
              'id': greenId,
              'path': green.path,
              'exposureSec': 90.0,
              'side': 'West',
            },
          ],
        });
        final build = DarkroomBuildPlan.fromJson({
          ...plan.toJson(),
          'groups': groups,
        });
        final preview = await service.previewRegistration(build);
        await service.run(
          build,
          Directory('${folder.path}/run'),
          accepted: preview,
        );

        final all = await IntegratedMastersDao(db).getAll();
        final rgb = all.singleWhere((m) => m.filter == 'RGB');
        final combined = all.where(
          (m) => const {'Baader R', 'G', 'B'}.contains(m.filter),
        );
        expect(combined, hasLength(3));
        expect(
          rgb.frameCount,
          combined.fold<int>(0, (n, m) => n + m.frameCount),
        );
        expect((jsonDecode(rgb.statsJson)['filters'] as List).toSet(), {
          'Baader R',
          'G',
          'B',
        });
      },
    );

    test('a resumed build exports again when its receipt does not name the '
        "composites' filters", () async {
      final groups = [
        for (final g in plan.toJson()['groups'] as List)
          Map<String, dynamic>.from(g as Map),
      ];
      final green = File('${folder.path}/G_0.fits');
      await green.writeAsString('raw input');
      final greenId = await db.imagesDao.createImage(
        CapturedImagesCompanion.insert(
          filePath: green.path,
          fileName: 'G_0.fits',
          exposureDuration: 90,
          capturedAt: DateTime(2026, 10, 22, 23),
          filter: const Value('G'),
        ),
      );
      groups.add({
        'label': 'Night of 2026-10-22 · G',
        'filter': 'G',
        'calibration': <String, dynamic>{},
        'lights': [
          {
            'id': greenId,
            'path': green.path,
            'exposureSec': 90.0,
            'side': 'West',
          },
        ],
      });
      final lrgb = DarkroomBuildPlan.fromJson({
        ...plan.toJson(),
        'groups': groups,
      });
      final output = Directory('${folder.path}/run');
      await service.run(
        lrgb,
        output,
        accepted: await service.previewRegistration(lrgb),
      );
      final receipt = File('${output.path}/delivery.json');
      final saved = jsonDecode(await receipt.readAsString()) as Map;
      (saved['composites'] as Map)
        ..remove('rgbFilters')
        ..remove('lrgbFilters');
      await receipt.writeAsString(jsonEncode(saved));

      await service.run(lrgb, output);
      expect(
        native.requests.where((r) => r['op'] == 'deliverUniform'),
        hasLength(2),
      );
    });

    test('a failing filter is reported and the others are built', () async {
      native.failFilters.add('R');
      final preview = await service.previewRegistration(plan);
      final report = await service.run(
        plan,
        Directory('${folder.path}/run'),
        accepted: preview,
      );
      expect(native.built, ['B', 'L', 'R']);
      expect([for (final r in report['results']) r['filter']], ['B', 'L']);
      expect(report['failures'].single['filter'], 'R');
      final delivery = native.requests.lastWhere(
        (r) => r['op'] == 'deliverUniform',
      );
      expect(delivery['masters'], hasLength(2));
      expect(await IntegratedMastersDao(db).getAll(), hasLength(2));
    });

    test(
      'excluding frames after a partial build rebuilds only the filters they touch',
      () async {
        native.failFilters.add('R');
        final preview = await service.previewRegistration(plan);
        final output = Directory('${folder.path}/run');
        await service.run(plan, output, accepted: preview);
        expect(native.built, ['B', 'L', 'R']);
        native.failFilters.clear();

        final edited = plan.withoutLights({paths['B1']!: 'Limits the crop'});
        await expectLater(
          service.run(edited, output),
          throwsA(isA<StateError>()),
          reason: 'an edited plan needs a fresh framing check',
        );
        final rechecked = await service.previewRegistration(
          edited,
          previous: preview,
        );
        final report = await service.run(edited, output, accepted: rechecked);
        expect(native.built, ['B', 'L', 'R', 'B', 'R']);
        expect(report['results'], hasLength(3));
        final journal =
            jsonDecode(await File('${output.path}/plan.json').readAsString())
                as Map;
        expect(jsonEncode(journal['plan']), jsonEncode(edited.toJson()));
      },
    );

    test(
      'changing processing rebuilds cached filters and saves the new choice',
      () async {
        final output = Directory('${folder.path}/processing-change');
        await service.run(
          plan,
          output,
          accepted: await service.previewRegistration(plan),
        );
        final changed = plan.withProcessing(
          plan.processing.copyWith(normalization: 'local', drizzleScale: 3),
        );
        await expectLater(service.run(changed, output), throwsStateError);
        await service.run(
          changed,
          output,
          accepted: await service.previewRegistration(changed),
        );
        expect(native.built, ['B', 'L', 'R', 'B', 'L', 'R']);
        await service.run(changed, output);
        expect(native.built, hasLength(6));
        expect(
          jsonDecode(
            await File('${output.path}/plan.json').readAsString(),
          )['plan']['processing']['drizzleScale'],
          3,
        );
      },
    );

    test('resume refuses changed source files', () async {
      final preview = await service.previewRegistration(plan);
      final output = Directory('${folder.path}/run');
      native.cancelFilters.add('B');
      await expectLater(
        service.run(plan, output, accepted: preview),
        throwsStateError,
      );
      await File(paths['L0']!).writeAsString('changed raw input');
      await expectLater(
        service.run(plan, output),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('input files changed'),
          ),
        ),
      );
      expect(native.built, ['B']);
    });

    test('a changed calibration choice rebuilds only that filter', () async {
      final preview = await service.previewRegistration(plan);
      final output = Directory('${folder.path}/run');
      await service.run(plan, output, accepted: preview);
      final json = plan.toJson();
      (json['groups'] as List).first['calibration'] = {'flat': paths['B0']};
      final changed = DarkroomBuildPlan.fromJson(json);
      await expectLater(
        service.run(changed, output),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Check framing again'),
          ),
        ),
      );
      await service.run(changed, output, accepted: preview);
      expect(native.built, ['B', 'L', 'R', 'B']);
    });

    test(
      'a new framing check rebuilds every filter when its reference changes',
      () async {
        final output = Directory('${folder.path}/run');
        await service.run(
          plan,
          output,
          accepted: await service.previewRegistration(plan),
        );
        final changed = DarkroomBuildPlan.fromJson(
          plan.toJson()..['referencePath'] = paths['B0'],
        );
        await expectLater(service.run(changed, output), throwsStateError);
        expect(native.built, ['B', 'L', 'R']);
        await service.run(
          changed,
          output,
          accepted: await service.previewRegistration(changed),
        );
        expect(native.built, ['B', 'L', 'R', 'B', 'L', 'R']);
        final exports = native.requests
            .where((r) => r['op'] == 'deliverUniform')
            .toList();
        expect(exports, hasLength(2));
        expect(exports.first['outputDir'], isNot(exports.last['outputDir']));
        expect(
          await Directory(exports.first['outputDir'] as String).exists(),
          isTrue,
          reason: 'the previous exported masters remain on disk',
        );
      },
    );

    test('adding the missing flats updates the build after framing', () async {
      final before = DarkroomBuildPlan.fromJson(
        plan.toJson()..['noFlatFilters'] = ['B', 'L', 'R'],
      );
      final output = Directory('${folder.path}/run');
      await service.run(
        before,
        output,
        accepted: await service.previewRegistration(before),
      );
      final json = before.toJson()..['noFlatFilters'] = ['L', 'R'];
      (json['groups'] as List).first['calibration'] = {'flat': paths['B0']};
      final changed = DarkroomBuildPlan.fromJson(json);
      await service.run(
        changed,
        output,
        accepted: await service.previewRegistration(changed),
      );
      expect(native.built, ['B', 'L', 'R', 'B']);
    });
  });

  group('unattended', () {
    Future<List<DbCapturedImage>> frames() async => [
      for (final f in await db.imagesDao.getAllImages())
        f.copyWith(sensorTemp: const Value(-10)),
    ];

    test(
      'default unattended build waits instead of omitting calibration',
      () async {
        await expectLater(
          service.buildUnattended(
            target: 'NGC891',
            frames: await frames(),
            directory: Directory('${folder.path}/strict'),
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'reason',
              contains('master flat'),
            ),
          ),
        );
        expect(native.built, isEmpty);
        expect(await Directory('${folder.path}/strict').exists(), isFalse);
      },
    );

    test('approved flat is pinned through checks and integration', () async {
      await File('${folder.path}/dark.fits').writeAsString('dark');
      for (final filter in ['B', 'L', 'R']) {
        await File(
          '${folder.path}/approved_$filter.fits',
        ).writeAsString('flat');
      }
      await DarkLibraryDao(db).addEntry(
        DarkLibraryCompanion.insert(
          filePath: '${folder.path}/dark.fits',
          exposureTime: 90,
          masterDarkPath: Value('${folder.path}/dark.fits'),
          temperature: const Value(-10),
        ),
      );
      for (final filter in ['B', 'L', 'R']) {
        await FlatLibraryDao(db).addEntry(
          filePath: '/newer_$filter.fits',
          filter: filter,
          temperature: -10,
        );
      }
      final selected = {
        for (final filter in ['B', 'L', 'R'])
          flatSetupKey(filter, null, null, 1, 1):
              '${folder.path}/approved_$filter.fits',
      };
      final result = await service.buildUnattended(
        target: 'NGC891',
        frames: await frames(),
        directory: Directory('${folder.path}/approved'),
        selectedFlats: selected,
      );
      expect(result.built, isTrue);
      for (final group in result.plan!.toJson()['groups'] as List) {
        expect(
          group['calibration']['flat'],
          '${folder.path}/approved_${group['filter']}.fits',
        );
      }
      expect(
        native.requests
            .where((r) => r['op'] == 'checkCalibration')
            .map((r) => (r['calibration'] as Map)['flat']),
        everyElement(contains('/approved_')),
      );
    });

    test(
      'night-end loads persisted processing choices and refuses invalid settings',
      () async {
        final defaults = await DarkroomProcessingOptions.load(db.settingsDao);
        expect(defaults.drizzleScale, 0);
        await db.settingsDao.setSetting(
          DarkroomProcessingOptions.settingsKey,
          jsonEncode(
            const DarkroomProcessingOptions(
              normalization: 'local',
              drizzleScale: 3,
              pixfrac: .8,
            ).toJson(),
          ),
        );
        service = makeService(
          processingSettings: () =>
              DarkroomProcessingOptions.load(db.settingsDao),
        );
        final result = await service.buildUnattended(
          requireCalibration: false,
          target: 'NGC891',
          frames: await frames(),
          directory: Directory('${folder.path}/saved-options'),
        );
        expect(result.built, isTrue);
        for (final request in native.requests.where(
          (r) => r['op'] == 'build',
        )) {
          expect(request['drizzle'], {'scale': 3, 'pixfrac': .8});
          expect(request['settings']['normalization']['mode'], 'local');
        }
        await db.settingsDao.setSetting(
          DarkroomProcessingOptions.settingsKey,
          '{"drizzleScale":9}',
        );
        native.requests.clear();
        await expectLater(
          service.buildUnattended(
            requireCalibration: false,
            target: 'NGC891',
            frames: await frames(),
            directory: Directory('${folder.path}/invalid-options'),
          ),
          throwsFormatException,
        );
        expect(native.requests.where((r) => r['op'] == 'build'), isEmpty);
      },
    );

    test('builds every filter when the crop meets the minimum', () async {
      final outcome = await service.buildUnattended(
        requireCalibration: false,
        target: 'NGC891',
        frames: await frames(),
        directory: Directory('${folder.path}/auto'),
      );
      expect(outcome.built, isTrue);
      expect(native.built, ['B', 'L', 'R']);
      expect(outcome.plan!.referencePath, contains('/L_'));
      expect(
        outcome.warnings.single,
        contains('No filter has flats (B, L, R)'),
        reason: 'no flats in the empty library',
      );
    });

    test('a new night folds into the build: only filters with new subs are '
        'rebuilt, on the same reference, and known lights are not registered '
        'again', () async {
      final directory = Directory('${folder.path}/auto/NGC891');
      final first = await service.buildUnattended(
        requireCalibration: false,
        target: 'NGC891',
        frames: await frames(),
        directory: directory,
      );
      expect(first.built, isTrue);
      expect(native.built, ['B', 'L', 'R']);

      // The next night images L only, and its lights score better than the
      // first night's reference.
      for (var i = 0; i < 2; i++) {
        final file = File('${folder.path}/L_n2_$i.fits');
        await file.writeAsString('raw input');
        await db.imagesDao.createImage(
          CapturedImagesCompanion.insert(
            filePath: file.path,
            fileName: 'L_n2_$i.fits',
            exposureDuration: 90,
            capturedAt: DateTime(2026, 10, 23, 23),
            filter: const Value('L'),
            qualityScore: const Value(99),
          ),
        );
      }
      native.requests.clear();
      final second = await service.buildUnattended(
        requireCalibration: false,
        target: 'NGC891',
        frames: await frames(),
        directory: directory,
      );
      expect(second.built, isTrue);
      expect(second.plan!.referencePath, first.plan!.referencePath);
      expect(native.built, ['B', 'L', 'R', 'L']);
      final rebuilt = native.requests.lastWhere((r) => r['op'] == 'build');
      expect(
        [
          for (final g in rebuilt['groups'] as List)
            for (final l in g['lights'] as List) l['path'],
        ],
        hasLength(4),
        reason: 'the rebuilt filter integrates both nights',
      );
      final prepass = native.requests.firstWhere(
        (r) => r['op'] == 'registrationPreview',
      );
      final known = [
        for (final g in prepass['groups'] as List)
          for (final l in g['lights'] as List)
            if (l['known'] != null) l['path'],
      ];
      expect(
        known,
        hasLength(6),
        reason: 'first-night lights reuse footprints',
      );
      final delivery = native.requests.lastWhere(
        (r) => r['op'] == 'deliverUniform',
      );
      expect(delivery['masters'], hasLength(3));
    });

    test('each fold keeps the latest export and the one before it, and the '
        'library holds one current master per filter', () async {
      final directory = Directory('${folder.path}/auto/NGC891');
      Future<void> addNight(int night) async {
        for (var i = 0; i < 2; i++) {
          final file = File('${folder.path}/L_n${night}_$i.fits');
          await file.writeAsString('raw input');
          await db.imagesDao.createImage(
            CapturedImagesCompanion.insert(
              filePath: file.path,
              fileName: 'L_n${night}_$i.fits',
              exposureDuration: 90,
              capturedAt: DateTime(2026, 10, 20 + night, 23),
              filter: const Value('L'),
            ),
          );
        }
      }

      List<String> exports() => [
        for (final e in directory.listSync())
          if (e is Directory && p.basename(e.path).startsWith('masters-'))
            p.basename(e.path),
      ]..sort();

      final made = <String>[];
      int? recipe;
      for (var fold = 0; fold < 3; fold++) {
        if (fold == 1) {
          // An edit made on the first fold's L master.
          final l = (await IntegratedMastersDao(
            db,
          ).getAll()).singleWhere((m) => m.filter == 'L');
          recipe = await RecipesDao(db).create(
            masterId: l.id,
            baseMasterPath: l.masterFitsPath!,
            name: 'My L',
            createdBy: RecipeAuthor.user,
          );
        }
        if (fold > 0) await addNight(fold + 1);
        final outcome = await service.buildUnattended(
          requireCalibration: false,
          target: 'NGC891',
          frames: await frames(),
          directory: directory,
        );
        expect(outcome.built, isTrue);
        final delivery = native.requests.lastWhere(
          (r) => r['op'] == 'deliverUniform',
        );
        made.add(p.basename(delivery['outputDir'] as String));
        // Export folders are named by a microsecond stamp.
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      expect(made.toSet(), hasLength(3));
      expect(
        exports(),
        [made[1], made[2]],
        reason: 'the oldest export is pruned; the previous one is a backup',
      );

      final rows = await IntegratedMastersDao(db).getAll();
      final byFilter = <String?, List<String?>>{};
      for (final row in rows) {
        byFilter.putIfAbsent(row.filter, () => []).add(row.masterFitsPath);
      }
      expect(byFilter.keys.toSet(), {'B', 'L', 'R'});
      for (final entry in byFilter.entries) {
        expect(entry.value, hasLength(1), reason: '${entry.key} once');
        expect(p.split(entry.value.single!), contains(made[2]));
      }
      // The edit followed the L master through both folds.
      final moved = (await RecipesDao(db).getById(recipe!))!;
      final currentL = rows.singleWhere((m) => m.filter == 'L');
      expect(moved.masterId, currentL.id);
      expect(moved.baseMasterPath, currentL.masterFitsPath);
    });

    test('waits for review below the minimum and integrates nothing', () async {
      native.retained = .5;
      final outcome = await service.buildUnattended(
        requireCalibration: false,
        target: 'NGC891',
        frames: await frames(),
        directory: Directory('${folder.path}/auto'),
      );
      expect(outcome.built, isFalse);
      expect(outcome.preview.retainedArea, .5);
      expect(native.built, isEmpty);
    });
  });
}
