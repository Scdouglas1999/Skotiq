import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_app/screens/settings/widgets/host_catalogs_section.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/errors.dart';
import '../../../../skotiq_core/test/harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _SwappableBackendNotifier extends BackendNotifier {
  _SwappableBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }

  void switchTo(SkotiqBackend backend) => state = backend;
}

const _installedStars = RemoteCatalogStatus(
  name: 'stars',
  status: 'installed',
  version: '4.2',
);

const _missingStars = RemoteCatalogStatus(
  name: 'stars',
  status: 'missing',
);

const _availableStars = RemoteAvailableCatalog(
  name: 'stars',
  displayName: 'HYG Stars',
  version: '4.2',
  description: 'Plate-solving star catalog',
  sizeBytes: 1024,
  requiredForPlateSolve: true,
);

void _stubCatalogs(
  _MockNetworkBackend backend, {
  List<RemoteCatalogStatus> status = const [],
  List<RemoteAvailableCatalog> available = const [],
  List<RemoteJob> running = const [],
}) {
  when(() => backend.host.catalogs.getCatalogStatus()).thenAnswer(
    (_) async => RemoteCatalogStatusResponse(
      catalogs: status,
      totalBytes: 0,
      dataDir: '/catalogs',
    ),
  );
  when(() => backend.host.catalogs.listAvailableCatalogs())
      .thenAnswer((_) async => available);
  when(() => backend.host.catalogs.runningDownloads())
      .thenAnswer((_) async => running);
}

/// Answers the follow of [jobId] with [end], handing [onUpdate] to the test.
void _stubFollow(
  _MockNetworkBackend backend,
  String jobId,
  Future<RemoteJob> end, {
  void Function(void Function(RemoteJob) onUpdate)? captured,
}) {
  when(
    () => backend.host.catalogs.followDownload(
      jobId,
      onUpdate: any(named: 'onUpdate'),
    ),
  ).thenAnswer((invocation) {
    captured?.call(
      invocation.namedArguments[#onUpdate] as void Function(RemoteJob),
    );
    return end;
  });
}

Future<_SwappableBackendNotifier> _pump(
  WidgetTester tester,
  _MockNetworkBackend backend,
) async {
  late _SwappableBackendNotifier notifier;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        backendProvider.overrideWith((ref) {
          notifier = _SwappableBackendNotifier(ref, backend);
          return notifier;
        }),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: const Scaffold(
            body: SettingsFormScope(
                narrow: true,
                child: SingleChildScrollView(child: HostCatalogsSection()))),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return notifier;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => registerFallbackValue((RemoteJob _) {}));

  testWidgets('a download the host is already running shows its progress',
      (tester) async {
    final backend = _MockNetworkBackend();
    const running = RemoteJob(
      jobId: 'phone-job',
      operation: 'catalog.download',
      state: 'running',
      progress: 0.42,
      progressMessage: 'Downloading stars: 42 MB of 100 MB',
      progressDetail: {'catalog': 'stars'},
    );
    _stubCatalogs(
      backend,
      status: const [_missingStars],
      available: const [_availableStars],
      running: const [running],
    );
    final end = Completer<RemoteJob>();
    _stubFollow(backend, 'phone-job', end.future);
    await _pump(tester, backend);

    expect(
      find.text('Downloading HYG Stars catalog on the imaging computer'),
      findsOneWidget,
    );
    expect(find.text('42%'), findsOneWidget);
    expect(find.text('Downloading stars: 42 MB of 100 MB'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(
            find.descendant(
              of: find.byKey(const Key('host-catalog-download')),
              matching: find.byType(LinearProgressIndicator),
            ),
          )
          .value,
      0.42,
    );
    expect(
      tester
          .widget<SkotiqButton>(find.widgetWithText(SkotiqButton, 'Download'))
          .onPressed,
      isNull,
    );

    _stubCatalogs(
      backend,
      status: const [_installedStars],
      available: const [_availableStars],
    );
    end.complete(
      const RemoteJob(
        jobId: 'phone-job',
        operation: 'catalog.download',
        state: 'succeeded',
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('host-catalog-download')), findsNothing);
    expect(find.widgetWithText(SkotiqButton, 'Installed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a download started here shows the host progress and cancels',
      (tester) async {
    final backend = _MockNetworkBackend();
    _stubCatalogs(
      backend,
      status: const [_missingStars],
      available: const [_availableStars],
    );
    when(() => backend.host.catalogs.downloadCatalog('stars')).thenAnswer(
      (_) async => const RemoteJob(
        jobId: 'catalog-job',
        operation: 'catalog.download',
        state: 'queued',
      ),
    );
    when(() => backend.host.catalogs.cancelDownload('catalog-job'))
        .thenAnswer((_) async {});
    final end = Completer<RemoteJob>();
    late void Function(RemoteJob) onUpdate;
    _stubFollow(
      backend,
      'catalog-job',
      end.future,
      captured: (update) => onUpdate = update,
    );
    await _pump(tester, backend);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Download'));
    await tester.pump();
    await tester.pump();
    expect(
      find.text('Waiting for the imaging computer to start the download…'),
      findsOneWidget,
    );

    onUpdate(
      const RemoteJob(
        jobId: 'catalog-job',
        operation: 'catalog.download',
        state: 'running',
        progress: 0.25,
        progressMessage: 'Downloading stars: 25 MB of 100 MB',
      ),
    );
    await tester.pump();
    expect(
      find.text('Downloading HYG Stars catalog on the imaging computer'),
      findsOneWidget,
    );
    expect(find.text('25%'), findsOneWidget);
    expect(find.text('Downloading stars: 25 MB of 100 MB'), findsOneWidget);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Cancel'));
    await tester.pump();
    verify(() => backend.host.catalogs.cancelDownload('catalog-job')).called(1);
    expect(find.text('Canceling…'), findsWidgets);

    end.complete(
      const RemoteJob(
        jobId: 'catalog-job',
        operation: 'catalog.download',
        state: 'cancelled',
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('host-catalog-download')), findsNothing);
    expect(find.text('Download canceled'), findsOneWidget);
    expect(find.textContaining('Download failed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing status row remains downloadable on a fresh rig',
      (tester) async {
    final backend = _MockNetworkBackend();
    _stubCatalogs(
      backend,
      status: const [_missingStars],
      available: const [_availableStars],
    );
    await _pump(tester, backend);

    expect(find.textContaining('No catalogs installed'), findsOneWidget);
    final download = tester.widget<SkotiqButton>(
      find.widgetWithText(SkotiqButton, 'Download'),
    );
    expect(download.onPressed, isNotNull);
    expect(
      tester
          .widget<SkotiqButton>(
            find.widgetWithText(SkotiqButton, 'Reload'),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('a catalog with no recorded checksum is not reported as corrupt',
      (tester) async {
    // Live against a real appliance, every installed catalog answered
    // {"ok":false,"errors":["no_expected_hash"]} — none of the metadata
    // sidecars carried a sha256 — and the page said
    // "Verify failed: Bad state: no_expected_hash". "Nothing to compare
    // against" is not "your plate-solve catalog is corrupt".
    final backend = _MockNetworkBackend();
    _stubCatalogs(
      backend,
      status: const [_installedStars],
      available: const [_availableStars],
    );
    when(() => backend.host.catalogs.verifyCatalog(name: 'stars')).thenAnswer(
      (_) async => const {
        'stars': RemoteCatalogVerifyResult(
          ok: false,
          errors: ['no_expected_hash'],
        ),
      },
    );
    await _pump(tester, backend);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Verify'));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('Verify failed'), findsNothing);
    expect(find.textContaining('no_expected_hash'), findsNothing);
    expect(find.textContaining('No checksum was recorded'), findsOneWidget);
    // …and it says so about the product name shown in the manifest, not the
    // wire key.
    expect(find.textContaining('HYG Stars'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed hash result is reported as verification failure',
      (tester) async {
    final backend = _MockNetworkBackend();
    _stubCatalogs(backend, status: const [_installedStars]);
    when(() => backend.host.catalogs.verifyCatalog(name: 'stars')).thenAnswer(
      (_) async => const {
        'stars': RemoteCatalogVerifyResult(
          ok: false,
          errors: ['checksum mismatch'],
        ),
      },
    );
    await _pump(tester, backend);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Verify'));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('Verify failed'), findsOneWidget);
    expect(find.textContaining('checksum mismatch'), findsOneWidget);
    expect(find.textContaining('catalog verified'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('download waits for terminal job and reports job failure',
      (tester) async {
    final backend = _MockNetworkBackend();
    _stubCatalogs(
      backend,
      status: const [_missingStars],
      available: const [_availableStars],
    );
    when(() => backend.host.catalogs.downloadCatalog('stars')).thenAnswer(
      (_) async => const RemoteJob(
        jobId: 'catalog-job',
        operation: 'catalog.download',
        state: 'queued',
      ),
    );
    _stubFollow(
      backend,
      'catalog-job',
      Future.value(
        const RemoteJob(
          jobId: 'catalog-job',
          operation: 'catalog.download',
          state: 'failed',
          error: {'message': 'upstream unavailable'},
        ),
      ),
    );
    await _pump(tester, backend);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Download'));
    await tester.pump();
    await tester.pump();

    verify(
      () => backend.host.catalogs.followDownload(
        'catalog-job',
        onUpdate: any(named: 'onUpdate'),
      ),
    ).called(1);
    expect(find.textContaining('Download failed'), findsOneWidget);
    expect(find.textContaining('upstream unavailable'), findsOneWidget);
    expect(find.text('HYG Stars installed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('removal requires confirmation', (tester) async {
    final backend = _MockNetworkBackend();
    _stubCatalogs(backend, status: const [_installedStars]);
    when(() => backend.host.catalogs.uninstallCatalog('stars'))
        .thenAnswer((_) async {});
    await _pump(tester, backend);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Remove'));
    await tester.pump();
    verifyNever(() => backend.host.catalogs.uninstallCatalog('stars'));

    await tester.tap(find.widgetWithText(SkotiqButton, 'Remove').last);
    await tester.pump();
    await tester.pump();

    verify(() => backend.host.catalogs.uninstallCatalog('stars')).called(1);
    expect(find.text('stars catalog removed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late action result from old rig cannot report on new rig',
      (tester) async {
    final hostA = _MockNetworkBackend();
    final hostB = _MockNetworkBackend();
    _stubCatalogs(hostA, status: const [_installedStars]);
    _stubCatalogs(
      hostB,
      status: const [_missingStars],
      available: const [_availableStars],
    );
    final verification = Completer<Map<String, RemoteCatalogVerifyResult>>();
    when(() => hostA.host.catalogs.verifyCatalog(name: 'stars'))
        .thenAnswer((_) => verification.future);
    final notifier = await _pump(tester, hostA);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Verify'));
    await tester.pump();
    notifier.switchTo(hostB);
    await tester.pump();
    await tester.pump();

    verification.complete(
      const {'stars': RemoteCatalogVerifyResult(ok: true)},
    );
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('catalog verified'), findsNothing);
    final download = tester.widget<SkotiqButton>(
      find.widgetWithText(SkotiqButton, 'Download'),
    );
    expect(download.onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a scope refusal tells the operator to re-pair with admin',
      (tester) async {
    final backend = _MockNetworkBackend();
    _stubCatalogs(
      backend,
      status: const [_missingStars],
      available: const [_availableStars],
    );
    when(() => backend.host.catalogs.downloadCatalog('stars')).thenThrow(
      const ServerError(
        code: 'insufficient_scope',
        message: 'Token scope is not permitted for this endpoint',
        httpStatus: 403,
      ),
    );
    await _pump(tester, backend);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Download'));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('Admin access'), findsOneWidget);
    expect(find.textContaining('Token scope is not permitted'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a token the rig no longer knows is not called a scope problem',
      (tester) async {
    final backend = _MockNetworkBackend();
    _stubCatalogs(
      backend,
      status: const [_missingStars],
      available: const [_availableStars],
    );
    // What the transport throws once the rig has refused this token.
    when(() => backend.host.catalogs.downloadCatalog('stars')).thenThrow(
      const ServerError(
        code: 'invalid_token',
        message: 'Access denied: Invalid authentication token (not retried: '
            'the host rejected this token)',
        httpStatus: 403,
      ),
    );
    await _pump(tester, backend);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Download'));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('Admin access'), findsNothing);
    expect(find.textContaining('Invalid authentication token'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
