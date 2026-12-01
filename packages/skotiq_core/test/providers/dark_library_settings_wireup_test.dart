import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart' show SkotiqBackend;
import 'package:skotiq_core/database.dart' show DarkGroupKey;
import 'package:skotiq_core/providers.dart'
    show BackendNotifier, backendProvider;
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/providers/dark_library_provider.dart';
import 'package:skotiq_core/src/providers/database_provider.dart';
import 'package:skotiq_core/src/providers/calibration_service_providers.dart';
import '../harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Dark library / calibration unification (§2.1 WIRE-UP #6)', () {
    late ProviderContainer container;
    late SkotiqDatabase database;

    setUp(() {
      database = SkotiqDatabase.forTesting(NativeDatabase.memory());
      container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(database)],
      );
    });

    tearDown(() async {
      container.dispose();
      await database.close();
    });

    test('remote settings read and write the imaging host only', () async {
      final backend = _MockNetworkBackend();
      when(backend.host.calibrationFrames.getDarkLibrarySettings).thenAnswer(
        (_) async => {'autoCalibrate': true, 'temperatureTolerance': 1.5},
      );
      when(
        () => backend.host.calibrationFrames.updateDarkLibrarySettings(
          autoCalibrate: false,
        ),
      ).thenAnswer((_) async => {'ok': true});
      when(
        () => backend.host.calibrationFrames.updateDarkLibrarySettings(
          temperatureTolerance: 2.0,
        ),
      ).thenAnswer((_) async => {'ok': true});
      final remote = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
        ],
      );
      addTearDown(remote.dispose);

      final settings = await remote.read(darkLibrarySettingsProvider.future);
      expect(settings.autoCalibrate, isTrue);
      expect(settings.temperatureTolerance, 1.5);

      final actions = remote.read(darkLibrarySettingsActionsProvider);
      await actions.setAutoCalibrate(false);
      await actions.setTemperatureTolerance(2);

      verify(
        () => backend.host.calibrationFrames.updateDarkLibrarySettings(
          autoCalibrate: false,
        ),
      ).called(1);
      verify(
        () => backend.host.calibrationFrames.updateDarkLibrarySettings(
          temperatureTolerance: 2.0,
        ),
      ).called(1);
    });

    test(
      'complete calibration settings read and write the imaging host only',
      () async {
        final backend = _MockNetworkBackend();
        when(() => backend.eventStream).thenAnswer((_) => const Stream.empty());
        when(backend.host.calibrationTools.getCalibrationSettings).thenAnswer(
          (_) async => {
            'autoCalibrate': true,
            'masterFlatPath': '/host/master_flat.fits',
            'masterBiasPath': null,
            'autoDarkFromLibrary': false,
            'manualDarkPath': '/host/master_dark.fits',
          },
        );
        when(
          () => backend.host.calibrationTools.updateCalibrationSettings(any()),
        ).thenAnswer((_) async => const {'status': 'updated'});

        final localFlatBefore = await database.settingsDao.getSetting(
          'calibration.master_flat_path',
        );
        final remote = ProviderContainer(
          overrides: [
            databaseProvider.overrideWithValue(database),
            backendProvider.overrideWith(
              (ref) => _FixedBackendNotifier(ref, backend),
            ),
          ],
        );
        addTearDown(remote.dispose);

        final notifier = remote.read(calibrationSettingsProvider.notifier);
        expect(notifier.state.isLoading, isTrue);
        // Programmatic callers are allowed to write before the initial GET
        // completes. The patch must wait for that snapshot and preserve every
        // unrelated host field instead of re-applying constructor defaults.
        await notifier.setMasterBiasPath('/host/new_bias.fits');

        expect(notifier.state.isLoading, isFalse);
        expect(notifier.state.loadError, null);
        expect(notifier.state.autoCalibrate, isTrue);
        expect(notifier.state.masterFlatPath, '/host/master_flat.fits');
        expect(notifier.state.masterBiasPath, '/host/new_bias.fits');
        expect(notifier.state.autoDarkFromLibrary, isFalse);
        expect(notifier.state.manualDarkPath, '/host/master_dark.fits');

        await notifier.setMasterFlatPath('/host/new_flat.fits');
        await notifier.setAutoDarkFromLibrary(true);

        verify(
          () => backend.host.calibrationTools.updateCalibrationSettings({
            'masterBiasPath': '/host/new_bias.fits',
          }),
        ).called(1);
        verify(
          () => backend.host.calibrationTools.updateCalibrationSettings({
            'masterFlatPath': '/host/new_flat.fits',
          }),
        ).called(1);
        verify(
          () => backend.host.calibrationTools.updateCalibrationSettings({
            'autoDarkFromLibrary': true,
          }),
        ).called(1);
        expect(
          await database.settingsDao.getSetting('calibration.master_flat_path'),
          localFlatBefore,
        );
      },
    );

    test(
      'remote library management actions never mutate the client DAO',
      () async {
        final backend = _MockNetworkBackend();
        when(
          () => backend.host.calibrationFrames.createDarkLibraryMaster(
            exposureTime: 60,
            gain: 100,
            offset: 10,
            binX: 1,
            binY: 1,
            outputPath: '/host/master.fits',
            frameType: 'dark',
          ),
        ).thenAnswer((_) async => {'id': 8, 'frameCount': 12});
        when(
          backend.host.calibrationFrames.cleanDarkLibraryOrphans,
        ).thenAnswer((_) async => 2);
        when(
          () => backend.host.calibrationFrames.deleteDark(4, deleteFile: true),
        ).thenAnswer((_) async {});
        when(
          () => backend.host.calibrationFrames.clearDarkLibrary(
            deleteFiles: false,
          ),
        ).thenAnswer((_) async => 5);
        when(
          () => backend.host.calibrationFrames.deleteDarkLibraryGroup(
            exposureTime: 60,
            gain: 100,
            offset: 10,
            binX: 1,
            binY: 1,
            frameType: 'dark',
            deleteFiles: true,
          ),
        ).thenAnswer((_) async => 3);
        when(
          () => backend.host.calibrationFrames.listDarks(),
        ).thenAnswer((_) async => const []);
        final remote = ProviderContainer(
          overrides: [
            databaseProvider.overrideWithValue(database),
            backendProvider.overrideWith(
              (ref) => _FixedBackendNotifier(ref, backend),
            ),
          ],
        );
        addTearDown(remote.dispose);
        final notifier = remote.read(darkLibraryNotifierProvider.notifier);

        await notifier.createMasterDark(
          exposureTime: 60,
          gain: 100,
          offset: 10,
          binX: 1,
          binY: 1,
          outputPath: '/host/master.fits',
        );
        await notifier.cleanOrphans();
        await notifier.deleteEntry(4, deleteFile: true);
        await notifier.clearLibrary();
        final removed = await notifier.deleteGroup(
          const DarkGroupKey(
            exposureTime: 60,
            gain: 100,
            offset: 10,
            binX: 1,
            binY: 1,
            frameType: 'dark',
          ),
          deleteFiles: true,
        );

        expect(removed, 3);
        expect(await database.darkLibraryDao.getAllEntries(), isEmpty);
        verify(
          backend.host.calibrationFrames.cleanDarkLibraryOrphans,
        ).called(1);
        verify(
          () => backend.host.calibrationFrames.deleteDark(4, deleteFile: true),
        ).called(1);
        verify(
          () => backend.host.calibrationFrames.clearDarkLibrary(
            deleteFiles: false,
          ),
        ).called(1);
      },
    );
  });
}
