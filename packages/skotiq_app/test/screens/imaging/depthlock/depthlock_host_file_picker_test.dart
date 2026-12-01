// On a linked client the master dark and flat are files on the imaging host,
// so "Choose one" browses the host's files and answers a host path. A path on
// this device would mean nothing to the host that reads the master.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/services/host_folders.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart' show ServerError;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_remote_protocol/wire.dart' show ApiErrorBody;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../harness/mock_database.dart' show inMemoryDatabaseOverride;
import '../../../../../skotiq_core/test/harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _PinnedBackendNotifier extends BackendNotifier {
  _PinnedBackendNotifier(super.ref, SkotiqBackend backend) {
    // ignore: invalid_use_of_protected_member
    state = backend;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the master picker browses the host and answers a host path', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);

    final backend = _MockNetworkBackend();
    when(
      () => backend.host.files.browseRemoteDirectories(
        path: any(named: 'path'),
        frameFiles: any(named: 'frameFiles'),
      ),
    ).thenAnswer((invocation) async {
      final path = invocation.namedArguments[#path] as String?;
      return path == null
          ? const RemoteDirectoryListing(
              currentPath: null,
              parentPath: null,
              directories: [
                RemoteDirectoryEntry(name: 'Image Output', path: '/host/out'),
              ],
            )
          : const RemoteDirectoryListing(
              currentPath: '/host/out',
              parentPath: null,
              directories: [
                RemoteDirectoryEntry(name: 'lights', path: '/host/out/lights'),
              ],
              files: [
                RemoteDirectoryEntry(
                  name: 'master_dark_300s.fits',
                  path: '/host/out/master_dark_300s.fits',
                ),
              ],
            );
    });

    final picked = <String?>[];
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith(
          (ref) => _PinnedBackendNotifier(ref, backend),
        ),
        linkedHostFilesProvider.overrideWithValue(backend.host.files),
        hostFoldersProvider
            .overrideWithValue(LinkedHostFolders(backend.host.files)),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ElevatedButton(
                onPressed: () async => picked.add(
                  await ref.read(hostFoldersProvider).pickFrameFile(
                        context,
                        title: 'Select master dark',
                      ),
                ),
                child: const Text('choose'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('choose'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Select master dark'), findsOneWidget);
    await tester.tap(find.text('Image Output'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // A file picker neither makes folders nor takes the folder on screen.
    expect(find.text('New folder'), findsNothing);
    expect(find.text('Use this folder'), findsNothing);
    await tester.tap(find.text('master_dark_300s.fits'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(picked, ['/host/out/master_dark_300s.fits']);
    verify(
      () => backend.host.files
          .browseRemoteDirectories(path: null, frameFiles: true),
    ).called(1);
    verify(
      () => backend.host.files.browseRemoteDirectories(
        path: '/host/out',
        frameFiles: true,
      ),
    ).called(1);
  });

  testWidgets('offering frames browses the host and answers host paths', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);

    final backend = _MockNetworkBackend();
    when(
      () => backend.host.files.browseRemoteDirectories(
        path: any(named: 'path'),
        frameFiles: any(named: 'frameFiles'),
      ),
    ).thenAnswer(
      (_) async => const RemoteDirectoryListing(
        currentPath: '/host/out/lights',
        parentPath: null,
        directories: [],
        files: [
          RemoteDirectoryEntry(
              name: 'm51_0001.fits', path: '/host/out/lights/m51_0001.fits'),
          RemoteDirectoryEntry(
              name: 'm51_0002.fits', path: '/host/out/lights/m51_0002.fits'),
          RemoteDirectoryEntry(
              name: 'm51_0003.fits', path: '/host/out/lights/m51_0003.fits'),
        ],
      ),
    );

    final picked = <List<String>>[];
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith(
          (ref) => _PinnedBackendNotifier(ref, backend),
        ),
        linkedHostFilesProvider.overrideWithValue(backend.host.files),
        hostFoldersProvider
            .overrideWithValue(LinkedHostFolders(backend.host.files)),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ElevatedButton(
                onPressed: () async => picked.add(
                  await ref.read(hostFoldersProvider).pickFrameFiles(context,
                      title: 'Offer frames to the goal'),
                ),
                child: const Text('offer'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('offer'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('m51_0001.fits'));
    await tester.pump();
    await tester.tap(find.text('m51_0003.fits'));
    await tester.pump();
    await tester.tap(find.text('Use 2 frames'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(picked, [
      ['/host/out/lights/m51_0001.fits', '/host/out/lights/m51_0003.fits'],
    ]);
  });

  testWidgets('a link without admin access types the host path of a frame', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);

    final backend = _MockNetworkBackend();
    when(
      () => backend.host.files.browseRemoteDirectories(
        path: any(named: 'path'),
        frameFiles: any(named: 'frameFiles'),
      ),
    ).thenThrow(
      const ServerError(
        code: ApiErrorBody.insufficientScope,
        message: 'admin access required',
        httpStatus: 403,
      ),
    );

    final picked = <List<String>>[];
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith(
          (ref) => _PinnedBackendNotifier(ref, backend),
        ),
        linkedHostFilesProvider.overrideWithValue(backend.host.files),
        hostFoldersProvider
            .overrideWithValue(LinkedHostFolders(backend.host.files)),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ElevatedButton(
                onPressed: () async => picked.add(
                  await ref.read(hostFoldersProvider).pickFrameFiles(context,
                      title: 'Offer frames to the goal'),
                ),
                child: const Text('offer'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('offer'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // A file is being picked, so the line asks for a file's path.
    expect(find.textContaining('Type the file path instead'), findsOneWidget);
    expect(find.textContaining('folder path'), findsNothing);
    await tester.tap(find.text('Type the host path'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(
      find.byKey(const ValueKey('remote_host_path_input')),
      '/host/out/lights/m51_0007.fits',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote_host_path_submit')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(picked, [
      ['/host/out/lights/m51_0007.fits'],
    ]);
  });
}
