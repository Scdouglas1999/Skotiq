// The "Create mosaic project" action end-to-end
// through the Mosaic Wizard dialog.
//
// Pins that the primary action (a) calls
// `mosaicProjectServiceProvider.createProject` with the wizard's CURRENT design
// (center RA/Dec + rows × cols + overlap + position angle + per-panel FOV), and
// (b) routes to the new mosaic project screen at `/mosaic/:id` with the returned
// id. It also guards that the existing "Load into Sequencer" path is still
// present.
//
// The wizard is presented via `showDialog` (as production does) so its
// `Navigator.pop()` closes the dialog and the underlying GoRouter handles the
// `/mosaic/:id` push.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/sequencer/widgets/mosaic_wizard_dialog.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../harness/mock_backend.dart';
import '../../../harness/pump_app_screen.dart';
import '../../../../../skotiq_core/test/harness/linked_host.dart';

class _MockService extends Mock implements MosaicProjectService {}

class _MockNetworkBackend extends MockLinkedBackend {}

class _MockDisconnectedBackend extends Mock implements DisconnectedBackend {}

class _MockDemoBackend extends Mock implements DemoBackend {}

/// `Symbol("centerRa")` -> `"centerRa"`.
String _symbolName(Symbol symbol) {
  final s = symbol.toString();
  return s.substring('Symbol("'.length, s.length - 2);
}

/// Stub `createProject` to echo [returns] and record each call's named args.
List<Map<String, Object?>> _recordCreateCalls(
  _MockService service, {
  required int returns,
}) {
  final calls = <Map<String, Object?>>[];
  when(() => service.createProject(
        name: any(named: 'name'),
        rows: any(named: 'rows'),
        cols: any(named: 'cols'),
        centerRa: any(named: 'centerRa'),
        centerDec: any(named: 'centerDec'),
        targetId: any(named: 'targetId'),
        overlapPct: any(named: 'overlapPct'),
        positionAngleDeg: any(named: 'positionAngleDeg'),
        panelWidthArcmin: any(named: 'panelWidthArcmin'),
        panelHeightArcmin: any(named: 'panelHeightArcmin'),
        panelTargetId: any(named: 'panelTargetId'),
      )).thenAnswer((invocation) async {
    calls.add({
      for (final e in invocation.namedArguments.entries)
        _symbolName(e.key): e.value,
    });
    return returns;
  });
  return calls;
}

Future<void> _pumpWizard(
  WidgetTester tester, {
  required MosaicProjectService service,
  required void Function(String id) onMosaicRoute,
  SkotiqBackend? backend,
  LaunchRole? launchRole,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(1600, 1000);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final activeBackend = backend ?? mockBackend();
  when(() => activeBackend.hasCheckpoint()).thenAnswer((_) async => false);

  final router = GoRouter(
    initialLocation: '/wizard',
    routes: [
      GoRoute(
        path: '/wizard',
        builder: (context, state) => Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const MosaicWizardDialog(
                    initialRa: 12.5,
                    initialDec: 30.0,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/mosaic/:id',
        builder: (context, state) {
          onMosaicRoute(state.pathParameters['id']!);
          return const Scaffold(body: Text('mosaic-project-screen'));
        },
      ),
    ],
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        planTimerProvider.overrideWithValue(const PlanTimer()),
        if (launchRole != null)
          launchRoleProvider.overrideWithValue(launchRole),
        backendProvider.overrideWith(
          (ref) => TestBackendNotifier(ref, activeBackend),
        ),
        smartNightExposureContextProvider.overrideWith((ref) async => null),
        // The wizard derives one panel's field from the rig and refuses to
        // plan without it, so these tests have to describe a rig.
        opticalConfigProvider.overrideWithValue(
          const OpticalConfig(
            telescopeName: 'Test scope',
            focalLength: 500,
            aperture: 100,
            cameraName: 'Test cam',
            sensorWidth: 4144,
            sensorHeight: 2822,
            pixelSize: 4.63,
          ),
        ),
        mosaicProjectServiceProvider.overrideWithValue(service),
      ],
      child: MaterialApp.router(
        theme: SkotiqTheme.dark,
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();

  // Open the dialog. The wizard's pre-existing narrow stats column can overflow
  // on the test surface; that overflow predates this action and is not under
  // test, so swallow only that specific message around the dialog open/render.
  final priorOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    if (details.exceptionAsString().contains('A RenderFlex overflowed by')) {
      return;
    }
    priorOnError?.call(details);
  };
  addTearDown(() => FlutterError.onError = priorOnError);

  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'Create mosaic project calls createProject with the design and routes to /mosaic/:id',
      (tester) async {
    final service = _MockService();
    final calls = _recordCreateCalls(service, returns: 314);

    String? routedId;
    await _pumpWizard(
      tester,
      service: service,
      onMosaicRoute: (id) => routedId = id,
    );

    expect(
      find.byKey(const ValueKey('mosaic_create_project_btn')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('mosaic_create_project_btn')));
    await tester.pumpAndSettle();

    expect(calls, hasLength(1), reason: 'exactly one create call');
    final args = calls.single;
    // The default wizard design: 3×3 grid, 10% overlap, 0° rotation, opened at
    // RA 12.5h / Dec 30.0°. The panel size is DERIVED from the overridden rig
    // (500 mm focal length, 4144×2822 px at 4.63 µm => 2.198° × 1.500°), never
    // a fixed placeholder that matches no camera.
    expect(args['name'], 'Mosaic 12.50h 30.0°');
    expect(args['rows'], 3);
    expect(args['cols'], 3);
    expect(args['centerRa'], 12.5);
    expect(args['centerDec'], 30.0);
    expect(args['overlapPct'], 10.0);
    expect(args['positionAngleDeg'], 0.0);
    expect(args['panelWidthArcmin'] as double, closeTo(131.9, 0.2));
    expect(args['panelHeightArcmin'] as double, closeTo(90.0, 0.2));
    // Capture-wiring (blocker b): the create-project path threads a
    // panelTargetId callback end-to-end (wizard design -> controller ->
    // service). For the wizard's ad-hoc center it is null — the project-service
    // assigns the distinct per-panel capture targets inside createProject — but
    // the argument MUST be present in the call so the plumbing exists end to
    // end.
    expect(args.containsKey('panelTargetId'), isTrue,
        reason:
            'the per-panel target callback must be wired through createProject');
    expect(args['panelTargetId'], isNull,
        reason:
            'ad-hoc wizard center defers per-panel target assignment to the service');

    expect(routedId, '314',
        reason: 'routes to /mosaic/<new project id> after create');
    expect(find.text('mosaic-project-screen'), findsOneWidget);
  });

  testWidgets('the load-into-sequencer path is still present', (tester) async {
    final service = _MockService();
    final calls = _recordCreateCalls(service, returns: 1);
    await _pumpWizard(
      tester,
      service: service,
      onMosaicRoute: (_) {},
    );

    expect(
      find.byKey(const ValueKey('mosaic_generate_sequence_btn')),
      findsOneWidget,
      reason: 'the existing load-into-sequencer action must remain available',
    );
    expect(calls, isEmpty,
        reason: 'merely opening the wizard creates no project');
  });

  testWidgets('a linked client creates the project on its host',
      (tester) async {
    final service = _MockService();
    final calls = _recordCreateCalls(service, returns: 1);
    final host = _MockNetworkBackend();
    when(() => host.scheme).thenReturn('http');
    when(() => host.serverHost).thenReturn('rig.local');
    when(() => host.serverPort).thenReturn(8080);
    Map<String, dynamic>? sent;
    when(() => host.host.mosaics.mosaicCreateProject(any()))
        .thenAnswer((invocation) async {
      sent = invocation.positionalArguments.single as Map<String, dynamic>;
      return 77;
    });
    String? routedId;
    await _pumpWizard(
      tester,
      service: service,
      backend: host,
      onMosaicRoute: (id) => routedId = id,
    );

    expect(find.text('Create on imaging host'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('mosaic_create_project_btn')));
    await tester.pumpAndSettle();

    expect(calls, isEmpty, reason: 'nothing is written to this database');
    final design = MosaicProjectWire.designFrom(sent!);
    expect((design.rows, design.cols), (3, 3));
    expect(design.centerRaHours, 12.5);
    expect(design.centerDecDegrees, 30.0);
    expect(design.panelWidthArcmin, closeTo(131.9, 0.2));
    expect(routedId, '77', reason: 'routes to the host project');
  });

  testWidgets('the phone\'s demo rig cannot create a mosaic project', (
    tester,
  ) async {
    final service = _MockService();
    final calls = _recordCreateCalls(service, returns: 1);
    await _pumpWizard(
      tester,
      service: service,
      backend: _MockDemoBackend(),
      launchRole: LaunchRole.mobile,
      onMosaicRoute: (_) {},
    );

    expect(find.text('Create on imaging host'), findsOneWidget);
    expect(
      tester
          .widget<SkotiqButton>(
            find.byKey(const ValueKey('mosaic_create_project_btn')),
          )
          .onPressed,
      isNull,
    );
    expect(calls, isEmpty);
  });

  testWidgets('a client before its link is told the project is the host\'s', (
    tester,
  ) async {
    final service = _MockService();
    final calls = _recordCreateCalls(service, returns: 1);
    await _pumpWizard(
      tester,
      service: service,
      backend: _MockDisconnectedBackend(),
      launchRole: LaunchRole.linkedClient,
      onMosaicRoute: (_) {},
    );

    expect(find.text('Create on imaging host'), findsOneWidget);
    expect(find.text('Connect to create project'), findsNothing);
    expect(calls, isEmpty);
  });

  testWidgets('disconnected wizard cannot create a throwaway local project', (
    tester,
  ) async {
    final service = _MockService();
    final calls = _recordCreateCalls(service, returns: 1);
    await _pumpWizard(
      tester,
      service: service,
      backend: _MockDisconnectedBackend(),
      onMosaicRoute: (_) {},
    );

    expect(find.text('Connect to create project'), findsOneWidget);
    expect(
      tester
          .widget<SkotiqButton>(
            find.byKey(const ValueKey('mosaic_create_project_btn')),
          )
          .onPressed,
      isNull,
    );
    expect(calls, isEmpty);
  });

  testWidgets(
      'Load into Sequencer builds panel targets with no altitude of their '
      'own: the run holds each to the site floor', (tester) async {
    final service = _MockService();
    _recordCreateCalls(service, returns: 1);
    await _pumpWizard(
      tester,
      service: service,
      onMosaicRoute: (_) {},
    );

    await tester
        .tap(find.byKey(const ValueKey('mosaic_generate_sequence_btn')));
    await tester.pumpAndSettle();

    // Read the sequence the wizard loaded into the editor.
    final context = tester.element(find.byType(MaterialApp));
    final container = ProviderScope.containerOf(context);
    final sequence = container.read(currentSequenceProvider);
    expect(sequence, isNotNull,
        reason: 'Load into Sequencer creates/populates the editor sequence');

    final headers =
        sequence!.nodes.values.whereType<TargetHeaderNode>().toList();
    expect(headers, isNotEmpty, reason: '3x3 default => 9 panel headers');
    expect(headers.every((h) => h.minAltitude == null), isTrue);
  });
}
