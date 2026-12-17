// The live-stacking panel: Stop must not destroy the stack, and frame counts
// must not share a unitless list with pixel counts.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/imaging/widgets/stacking_panel.dart';
import 'package:skotiq_core/backend.dart' show HostLiveStack;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart' show DeviceTraits;
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;
import 'package:skotiq_app/services/path_picker_port.dart';
import '../../harness/fake_path_picker.dart';
import 'package:skotiq_core/utils.dart' show ExportTarget;

/// Ordered log of the operations the panel performed, so "saved before the
/// stacker was released" is provable and not merely plausible.
final _log = <String>[];

class _RecordingLiveStackingNotifier extends LiveStackingNotifier {
  _RecordingLiveStackingNotifier(super.ref, LiveStackingState initial) {
    // ignore: invalid_use_of_protected_member
    state = initial;
  }

  int stopCalls = 0;

  @override
  Future<void> stop({bool throwOnFailure = false}) async {
    stopCalls++;
    _log.add('stop');
    // ignore: invalid_use_of_protected_member
    state = LiveStackingState(config: state.config);
  }
}

class _MockHostLiveStack extends Mock implements HostLiveStack {}

class _FakeLiveStackingService implements LiveStackingService {
  _FakeLiveStackingService({this.onHost = false});

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  String masterFileName({
    required int frames,
    String? filterKey,
    required DateTime at,
  }) =>
      liveStackMasterFileName(
        frames: frames,
        filterKey: filterKey,
        at: at,
        extension: 'fits',
      );

  /// The stack accumulates on a linked imaging host.
  final bool onHost;
  final saved = <String>[];
  bool failSave = false;

  @override
  bool get readsHost => onHost;

  @override
  Future<LiveStackingResult> getCurrentResult({
    String? filterKey,
    int? maxDimension,
  }) async =>
      const LiveStackingResult(
        width: 1920,
        height: 1080,
        data: [],
        stats: _stats,
      );

  @override
  Future<LiveStackingMasterSave> saveMaster({
    required String filePath,
    String? filterKey,
  }) async {
    // Mirrors the real service: FITS is the master, PNG is the render, and any
    // other extension is refused rather than renaming the operator's file.
    final extension = filePath.contains('.')
        ? filePath.substring(filePath.lastIndexOf('.')).toLowerCase()
        : '';
    const writable = {'', '.fits', '.fit', '.fts', '.png'};
    if (!writable.contains(extension)) {
      _log.add('save-wrong-format');
      throw LiveStackingMasterFormatUnsupported(
        extension,
        reason: 'the live stacker writes a FITS master of the integration or a '
            'PNG of the render, and nothing else',
      );
    }
    if (failSave) {
      _log.add('save-failed');
      throw StateError('destination is not writable');
    }
    saved.add(filePath);
    _log.add('save');
    return extension == '.png'
        ? LiveStackingMasterSave(
            filePath: filePath,
            stackedFrameCount: 32,
            format: LiveStackingMasterFormat.linearMono16,
          )
        : LiveStackingMasterSave(
            filePath: filePath,
            stackedFrameCount: 32,
            format: LiveStackingMasterFormat.fitsMaster,
            totalIntegrationSecs: 3840.0,
            dateObs: '2026-08-14T03:21:09.000',
          );
  }
}

const _stats = LiveStackingStats(
  stackedFrameCount: 32,
  totalFramesAttempted: 32,
  rejectedAlignmentFailures: 0,
  avgMatchedPairs: 39.0,
  avgAlignmentResidual: 0.52,
  totalSigmaRejectedPixels: 7300000,
);

typedef _Harness = ({
  _RecordingLiveStackingNotifier stacker,
  _FakeLiveStackingService service,
});

Future<_Harness> _pumpPanel(
  WidgetTester tester, {
  String? destination,
  bool failSave = false,
  bool onHost = false,
  bool nativeLibrary = true,
  HostLiveStack? host,
}) async {
  DeviceTraits.debugOverride =
      nativeLibrary ? DeviceTraits.desktop : DeviceTraits.phone;
  addTearDown(() => DeviceTraits.debugOverride = null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(420, 1600);
  addTearDown(() {
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });
  _log.clear();

  late _RecordingLiveStackingNotifier stacker;
  final container = ProviderContainer(
    overrides: [
      inMemoryDatabaseOverride(),
      isRemoteModeProvider.overrideWithValue(false),
      connectedCameraIdProvider.overrideWithValue(null),
      pathPickerProvider.overrideWithValue(
        FakePathPicker(
          onExportTarget: (request) async {
            _log.add('pick:${request.suggestedName}');
            expect(
                request.typeLabels, ['Stacked master (FITS, or PNG render)']);
            expect(request.extensions, ['fits', 'fit', 'fts', 'png']);
            return destination == null
                ? null
                : ExportTarget(path: destination, needsShareSheet: false);
          },
        ),
      ),
      liveStackingServiceProvider.overrideWith(
        (ref) => _FakeLiveStackingService(onHost: onHost)..failSave = failSave,
      ),
      // The library's own file reads and thumbnail writes are covered in the
      // core package; here the header and thumbnail are stand-ins.
      liveStackMasterLibraryProvider.overrideWith((ref) {
        final service = ref.watch(liveStackingServiceProvider);
        return LiveStackMasterLibrary(
          currentResult: service.getCurrentResult,
          saveMaster: (path) => service.saveMaster(filePath: path),
          writePreview: (_, __) async {},
          masters: ref.watch(integratedMastersDaoProvider),
          readHeader: (_) async => FrameHeader(const {'OBJECT': 'M 31'}),
        );
      }),
      if (host != null)
        liveStackMasterSaverProvider.overrideWith(
          (ref) => LinkedLiveStackMasterSaver(
            host: host,
            render: ref.watch(liveStackMasterLibraryProvider),
          ),
        ),
      liveStackingProvider.overrideWith((ref) {
        stacker = _RecordingLiveStackingNotifier(
          ref,
          const LiveStackingState(
            status: LiveStackingStatus.running,
            stats: _stats,
            lastFrameSigmaRejectedPixels: 271800,
            lastFrameTotalPixels: 2073600,
          ),
        );
        return stacker;
      }),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: const Scaffold(
          body: StackingPanel(colors: SkotiqColors.dark),
        ),
      ),
    ),
  );
  await tester.pump();
  return (
    stacker: stacker,
    service:
        container.read(liveStackingServiceProvider) as _FakeLiveStackingService,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Stop does not discard an accumulated stack unprompted',
      (tester) async {
    final harness = await _pumpPanel(tester);

    await tester.tap(find.text('Stop'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      harness.stacker.stopCalls,
      0,
      reason: '32 stacked frames must not be released without a prompt',
    );
    expect(find.text('Keep this stack?'), findsOneWidget);
  });

  testWidgets('Discard is an explicit choice that then releases the stack',
      (tester) async {
    final harness = await _pumpPanel(tester);

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();

    expect(harness.stacker.stopCalls, 1);
    expect(harness.service.saved, isEmpty);
  });

  testWidgets('Save master writes the stack out before releasing it',
      (tester) async {
    final harness = await _pumpPanel(tester, destination: '/tmp/master.fits');

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save master'));
    await tester.pumpAndSettle();

    expect(harness.service.saved, ['/tmp/master.fits']);
    expect(harness.stacker.stopCalls, 1);
    final ops = _log.where((e) => !e.startsWith('pick:')).toList();
    expect(ops, ['save', 'stop'],
        reason: 'the master must be on disk before the stacker is released');
    expect(find.textContaining('/tmp/master.fits'), findsOneWidget);
    // Decision 8: the master carries its integration, so the confirmation can
    // state it instead of naming a frame count alone.
    expect(find.textContaining('3840 s integration'), findsOneWidget);
    expect(find.textContaining('added to the Darkroom'), findsOneWidget);
  });

  testWidgets('a saved FITS master is registered in the master library',
      (tester) async {
    await _pumpPanel(tester, destination: '/tmp/master.fits');

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save master'));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(StackingPanel)),
    );
    final rows = await tester.runAsync(
      () => container.read(integratedMastersDaoProvider).getAll(),
    );
    final row = rows!.single;
    expect(row.masterFitsPath, '/tmp/master.fits');
    expect(row.name, 'M 31 live stack');
    expect(row.frameCount, 32);
    expect(row.totalIntegrationSeconds, 3840);
    expect((row.width, row.height), (1920, 1080));
    expect(row.status, IntegratedMasterStatus.finalized);
  });

  testWidgets('a PNG render is saved but not registered as a master',
      (tester) async {
    await _pumpPanel(tester, destination: '/tmp/render.png');

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save master'));
    await tester.pumpAndSettle();

    expect(find.textContaining('added to the Darkroom'), findsNothing);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(StackingPanel)),
    );
    final rows = await tester.runAsync(
      () => container.read(integratedMastersDaoProvider).getAll(),
    );
    expect(rows, isEmpty);
  });

  // The default destination is the data product, not the render: an operator
  // who accepts the suggested name gets a FITS master.
  testWidgets('the suggested destination is a FITS master', (tester) async {
    await _pumpPanel(tester, destination: '/tmp/master.fits');

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save master'));
    await tester.pumpAndSettle();

    final picked = _log.firstWhere((e) => e.startsWith('pick:'));
    expect(picked, endsWith('.fits'));
    expect(picked, contains('32frames'));
  });

  group('on a linked client', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('linked_master_'));
    tearDown(() => temp.deleteSync(recursive: true));

    _MockHostLiveStack hostSaving({bool copyFails = false}) {
      final host = _MockHostLiveStack();
      when(() => host.stackingSaveMaster(filterKey: any(named: 'filterKey')))
          .thenAnswer((_) async {
        _log.add('host-save');
        return {
          'masterId': 41,
          'fileName': 'stack_32frames.fits',
          'stackedFrameCount': 32,
          'totalIntegrationSecs': 3840.0,
        };
      });
      when(() => host.stackingDownloadMaster(any(), any()))
          .thenAnswer((invocation) async {
        if (copyFails) throw const SocketException('link dropped');
        final path = invocation.positionalArguments[1] as String;
        File(path).writeAsBytesSync([83, 73, 77, 80]);
      });
      return host;
    }

    for (final nativeLibrary in [true, false]) {
      testWidgets(
          '${nativeLibrary ? 'a desktop' : 'a phone'} saves the host\'s FITS '
          'master under the suggested name', (tester) async {
        final destination = '${temp.path}/master.fits';
        final host = hostSaving();
        final harness = await _pumpPanel(
          tester,
          onHost: true,
          nativeLibrary: nativeLibrary,
          destination: destination,
          host: host,
        );

        await tester.tap(find.text('Stop'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save master'));
        await tester.pumpAndSettle();

        final picked = _log.firstWhere((e) => e.startsWith('pick:'));
        expect(picked, endsWith('.fits'));
        verify(() => host.stackingDownloadMaster(41, destination)).called(1);
        expect(File(destination).readAsBytesSync(), [83, 73, 77, 80]);
        expect(harness.service.saved, isEmpty,
            reason: 'the host writes the master, not this client');
        expect(harness.stacker.stopCalls, 1);
        expect(
            find.textContaining("the imaging host's Darkroom"), findsOneWidget);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(StackingPanel)),
        );
        final rows = await tester.runAsync(
          () => container.read(integratedMastersDaoProvider).getAll(),
        );
        expect(rows, isEmpty, reason: "the master is the host's row");
      });
    }

    testWidgets(
        'a copy that fails after the host saved still releases the '
        'stack and says where the master is', (tester) async {
      final harness = await _pumpPanel(
        tester,
        onHost: true,
        destination: '${temp.path}/master.fits',
        host: hostSaving(copyFails: true),
      );

      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save master'));
      await tester.pumpAndSettle();

      expect(harness.stacker.stopCalls, 1);
      expect(
        find.textContaining('saved on the imaging host as stack_32frames.fits'),
        findsOneWidget,
      );
    });
  });

  testWidgets(
      'a device without the native library and no host is not offered a '
      'master it cannot write', (tester) async {
    await _pumpPanel(tester, nativeLibrary: false);

    expect(
      find.byKey(const ValueKey('stacking_panel_save_master_btn')),
      findsNothing,
    );
    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    expect(find.text('Save master'), findsNothing);
    expect(find.text('Discard'), findsOneWidget);
    expect(find.textContaining('This device cannot write the master'),
        findsOneWidget);
  });

  testWidgets('a canceled destination leaves the stack running',
      (tester) async {
    final harness = await _pumpPanel(tester);

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save master'));
    await tester.pumpAndSettle();

    expect(harness.service.saved, isEmpty);
    expect(harness.stacker.stopCalls, 0,
        reason: 'canceling the save must not cost the operator the stack');
  });

  testWidgets('a failed save leaves the stack running', (tester) async {
    final harness = await _pumpPanel(
      tester,
      destination: '/nope/master.png',
      failSave: true,
    );

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save master'));
    await tester.pumpAndSettle();

    expect(harness.stacker.stopCalls, 0);
    expect(find.text('Could not save the stacked master'), findsOneWidget);
  });

  // Typing `stack_master.fits` into the save chooser must not produce
  // `stack_master.png` on disk: a silently swapped extension leaves the operator
  // believing they have a FITS master with a header, WCS and integration
  // metadata when they have a picture. A format the stacker cannot write is
  // refused with the reason rather than renamed.
  testWidgets('a format the stacker cannot write is refused, not renamed',
      (tester) async {
    final harness = await _pumpPanel(
      tester,
      destination: '/tmp/sk-audit/stack_master.tif',
    );

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save master'));
    await tester.pumpAndSettle();

    expect(harness.service.saved, isEmpty);
    expect(
      harness.stacker.stopCalls,
      0,
      reason: 'nothing was written, so the stack must survive',
    );
    expect(find.text('That master cannot be written here'), findsOneWidget);
    expect(find.textContaining('.tif'), findsWidgets);
  });

  testWidgets('the Stop prompt names the format it is about to write',
      (tester) async {
    await _pumpPanel(tester);

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();

    expect(find.textContaining('FITS master'), findsOneWidget);
  });

  testWidgets(
      'on a linked client the Stop prompt says only a PNG render is saved '
      'here', (tester) async {
    await _pumpPanel(tester, onHost: true);

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();

    expect(find.textContaining('only a PNG of the render'), findsOneWidget);
    expect(find.textContaining('A FITS master carrying'), findsNothing);
  });

  testWidgets('Statistics rows carry units for frames and for pixels',
      (tester) async {
    await _pumpPanel(tester);

    final frameReadouts = tester
        .widgetList<Readout>(find.byType(Readout))
        .where((r) => r.unit == 'frames')
        .toList();
    expect(frameReadouts, hasLength(3));
    expect(frameReadouts.first.value, '32');
    expect(find.text('7.3M px'), findsOneWidget);
    expect(find.text('271.8K px'), findsOneWidget);
    expect(find.text('PIXELS REJECTED BY SIGMA CLIPPING'), findsOneWidget);
  });

  testWidgets(
    'multi-filter Stop prompts even when selected filter has 0 frames and saves all non-empty filters via library',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 1600);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });
      _log.clear();

      final savedFilterKeys = <String?>[];
      late _RecordingLiveStackingNotifier stacker;
      final container = ProviderContainer(
        overrides: [
          inMemoryDatabaseOverride(),
          isRemoteModeProvider.overrideWithValue(false),
          connectedCameraIdProvider.overrideWithValue(null),
          pathPickerProvider.overrideWithValue(
            FakePathPicker(
              onExportTarget: (request) async {
                _log.add('pick:${request.suggestedName}');
                return ExportTarget(
                  path: '/tmp/sk-audit/${request.suggestedName}',
                  needsShareSheet: false,
                );
              },
            ),
          ),
          liveStackingServiceProvider.overrideWith(
            (ref) => _FakeLiveStackingService(),
          ),
          liveStackMasterLibraryProvider.overrideWith((ref) {
            final service = ref.watch(liveStackingServiceProvider);
            return LiveStackMasterLibrary(
              currentResult: service.getCurrentResult,
              currentResultForFilter: (_) => service.getCurrentResult(),
              saveMaster: (path) => service.saveMaster(filePath: path),
              saveMasterForFilter: (filterKey, path) {
                savedFilterKeys.add(filterKey);
                return service.saveMaster(filePath: path);
              },
              writePreview: (_, __) async {},
              masters: ref.watch(integratedMastersDaoProvider),
              readHeader: (_) async => FrameHeader(const {'OBJECT': 'M 31'}),
            );
          }),
          liveStackingProvider.overrideWith((ref) {
            stacker = _RecordingLiveStackingNotifier(
              ref,
              LiveStackingState(
                status: LiveStackingStatus.running,
                // Selected filter OIII is empty (0 frames), while Ha has 5
                // frames and L has 3 frames — Stop must NOT silently discard!
                selectedFilterKey: 'OIII',
                stats: const LiveStackingStats(stackedFrameCount: 0),
                filterStacks: {
                  'L': FilterStackSnapshot(
                    filterKey: 'L',
                    stats: const LiveStackingStats(stackedFrameCount: 3),
                    previewWidth: 2,
                    previewHeight: 2,
                  ),
                  'Ha': FilterStackSnapshot(
                    filterKey: 'Ha',
                    stats: const LiveStackingStats(stackedFrameCount: 5),
                    previewWidth: 2,
                    previewHeight: 2,
                  ),
                  'OIII': FilterStackSnapshot(
                    filterKey: 'OIII',
                    stats: const LiveStackingStats(stackedFrameCount: 0),
                  ),
                },
              ),
            );
            return stacker;
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: const Scaffold(
              body: SingleChildScrollView(
                child: StackingPanel(colors: SkotiqColors.dark),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();

      // Must prompt for the 8 total stacked frames rather than silently dropping Ha & L.
      expect(find.text('Keep this stack?'), findsOneWidget);
      expect(find.textContaining('8 stacked frames'), findsOneWidget);
      expect(stacker.stopCalls, 0);

      await tester.tap(find.text('Save master'));
      await tester.pumpAndSettle();

      expect(savedFilterKeys, ['L', 'Ha']);
      expect(stacker.stopCalls, 1);
      final masters =
          await container.read(integratedMastersDaoProvider).getAll();
      expect(masters, hasLength(2));
    },
  );
}
