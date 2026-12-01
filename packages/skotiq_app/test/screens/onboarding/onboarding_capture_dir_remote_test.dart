import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/onboarding/steps/capture_dir_step.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../../../skotiq_core/test/harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _PinnedBackendNotifier extends BackendNotifier {
  _PinnedBackendNotifier(super.ref, SkotiqBackend backend) {
    // ignore: invalid_use_of_protected_member
    state = backend;
  }
}

void main() {
  testWidgets('remote onboarding browses and validates the host filesystem',
      (tester) async {
    final database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final backend = _MockNetworkBackend();
    when(() => backend.host.files
        .browseRemoteDirectories(path: any(named: 'path'))).thenAnswer(
      (_) async => const RemoteDirectoryListing(
        currentPath: '/host/captures',
        parentPath: null,
        directories: [],
      ),
    );
    when(
      () => backend.host.files.validateRemoteDirectory(
        '/host/captures',
        mustExist: true,
        mustBeWritable: true,
      ),
    ).thenAnswer(
      (_) async => HostDirectoryVerdict.fromJson({
        'valid': true,
        'normalizedPath': '/host/captures',
      }),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          backendProvider.overrideWith(
            (ref) => _PinnedBackendNotifier(ref, backend),
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: OnboardingCaptureDirStep()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Browse'));
    await tester.pumpAndSettle();
    expect(find.text('Choose capture folder on host'), findsOneWidget);

    await tester.tap(find.text('Use this folder'));
    await tester.pumpAndSettle();

    expect(find.text('/host/captures'), findsOneWidget);
    verify(() => backend.host.files.browseRemoteDirectories(path: null))
        .called(1);
    verify(
      () => backend.host.files.validateRemoteDirectory(
        '/host/captures',
        mustExist: true,
        mustBeWritable: true,
      ),
    ).called(1);
  });
}
