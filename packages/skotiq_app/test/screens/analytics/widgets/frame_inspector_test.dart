// One frame inspector: opened from a forensic record or from a captured
// image, it shows the same frame with the same facts and controls.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/analytics/widgets/frame_detail_dialog.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart'
    show
        BackendNotifier,
        LaunchRole,
        backendProvider,
        forensicsServiceProvider,
        launchRoleProvider;
import 'package:skotiq_core/services.dart'
    show ForensicsService, imagingRecordsProvider;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../harness/mock_database.dart' show inMemoryDatabaseOverride;

DbCapturedImage _frame({bool accepted = false}) => DbCapturedImage(
      id: 7,
      filePath: '/captures/m31_L_0007.fits',
      fileName: 'm31_L_0007.fits',
      fileFormat: 'fits',
      frameType: 'light',
      exposureDuration: 120,
      binX: 1,
      binY: 1,
      capturedAt: DateTime.utc(2026, 8, 13, 9, 7),
      createdAt: DateTime.utc(2026, 8, 13, 9, 7),
      isAccepted: accepted,
      rejectionReason: 'star count 15 below minimum 80',
      isPlateSolved: false,
      hfr: 2.1,
      starCount: 15,
      filter: 'L',
    );

FrameForensicsRecord _record({int? capturedImageId = 7}) =>
    FrameForensicsRecord(
      id: 'r1',
      capturedImageId: capturedImageId,
      sessionId: 's1',
      sequenceRunId: null,
      nodeId: null,
      frameIndex: 7,
      totalFrames: 20,
      rejectPath: '/captures/Reject/m31_L_0007.fits',
      reason: 'star count 15 below minimum 80',
      likelyCause: LikelyCause.cloudPassage,
      evidence: const ['Sky brightness dropped 0.70 mag in last 60s'],
      environment: const ForensicEnvironment(cloudCoverPercent: 78),
      hfr: 2.1,
      eccentricity: 0.4,
      starCount: 15,
      createdAt: DateTime.utc(2026, 8, 13, 9, 7),
    );

class _Records extends Mock implements ImagingRecords {
  final DbCapturedImage? image;
  final bool unreachable;
  _Records(this.image, {this.unreachable = false});

  @override
  Future<DbCapturedImage?> getImageById(int id) async {
    if (unreachable) throw StateError('host did not answer');
    return id == image?.id ? image : null;
  }
}

class _Forensics extends Mock implements ForensicsService {
  final FrameForensicsRecord? record;
  _Forensics(this.record);

  @override
  Future<FrameForensicsRecord?> loadForCapturedImage(int id) async =>
      id == record?.capturedImageId ? record : null;
}

/// A linked imaging host whose database holds the forensic record.
class _Host extends Mock implements NetworkBackend, HostForensics {
  final FrameForensicsRecord record;
  _Host(this.record) {
    RemoteHost.attach(this, domains: [this]);
  }

  @override
  Future<FrameForensicsRecord?> loadForCapturedImage(int id) async =>
      id == record.capturedImageId ? record : null;
}

class _LinkedBackendNotifier extends BackendNotifier {
  _LinkedBackendNotifier(super.ref, SkotiqBackend backend) {
    // ignore: invalid_use_of_protected_member
    state = backend;
  }
}

Future<void> _pump(
  WidgetTester tester,
  Widget dialog, {
  DbCapturedImage? stored,
  FrameForensicsRecord? forensic,
  bool unreachable = false,
}) async {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      inMemoryDatabaseOverride(),
      imagingRecordsProvider.overrideWith(
        (ref) => _Records(stored, unreachable: unreachable),
      ),
      forensicsServiceProvider.overrideWithValue(_Forensics(forensic)),
    ],
    child: MaterialApp(
      theme: SkotiqTheme.dark,
      home: Scaffold(body: Center(child: dialog)),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets(
      'a forensic record of a captured frame shows that frame with its '
      'reject control and what was recorded with it', (tester) async {
    await _pump(tester, FrameDetailDialog(record: _record()), stored: _frame());

    expect(find.text('Why did this fail?'), findsOneWidget);
    expect(find.text('Cloud passage'), findsOneWidget);
    expect(find.text('m31_L_0007.fits'), findsOneWidget);
    expect(find.text('Restore frame'), findsOneWidget);
    expect(find.bySemanticsLabel('Exposure: 120 s'), findsOneWidget);
    expect(find.bySemanticsLabel('Frame: 7 of 20'), findsOneWidget);
    expect(find.bySemanticsLabel('Eccentricity: 0.40'), findsOneWidget);
    expect(find.bySemanticsLabel('Cloud cover: 78%'), findsOneWidget);
  });

  testWidgets(
      'a record with no captured frame shows the forensic facts and no '
      'reject control', (tester) async {
    await _pump(
        tester, FrameDetailDialog(record: _record(capturedImageId: null)));

    expect(find.text('Cloud passage'), findsOneWidget);
    expect(find.text('m31_L_0007.fits'), findsOneWidget);
    expect(find.text('Restore frame'), findsNothing);
    expect(find.text('Reject frame'), findsNothing);
    expect(
      find.bySemanticsLabel('File: /captures/Reject/m31_L_0007.fits'),
      findsOneWidget,
    );
  });

  testWidgets('a captured frame opened on its own keeps the rejected banner',
      (tester) async {
    await _pump(tester, FrameDetailDialog(image: _frame()));

    expect(find.textContaining('Rejected', findRichText: true), findsOneWidget);
    expect(find.text('Restore frame'), findsOneWidget);
  });

  testWidgets(
      'a rejected frame opened from the Analytics rail says why the grader '
      'rejected it', (tester) async {
    await _pump(tester, FrameDetailDialog(image: _frame()),
        forensic: _record());

    expect(find.text('Why did this fail?'), findsOneWidget);
    expect(find.text('Cloud passage'), findsOneWidget);
    expect(
      find.text('Sky brightness dropped 0.70 mag in last 60s'),
      findsOneWidget,
    );
    expect(find.text('Restore frame'), findsOneWidget);
  });

  Widget opener(int imageId) => Builder(
        builder: (context) => TextButton(
          onPressed: () =>
              FrameDetailDialog.showForFrame(context, imageId: imageId),
          child: const Text('open'),
        ),
      );

  testWidgets(
      'a frame with no forensic record opens on its captured row, not a dead '
      'end', (tester) async {
    await _pump(tester, opener(7), stored: _frame());
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(FrameDetailDialog), findsOneWidget);
    expect(find.text('m31_L_0007.fits'), findsOneWidget);
    expect(find.text('Restore frame'), findsOneWidget);
    expect(find.text('No forensic record'), findsNothing);
  });

  testWidgets('a frame this machine has no record of says so', (tester) async {
    await _pump(tester, opener(99));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(FrameDetailDialog), findsNothing);
    expect(find.text('Frame not found'), findsOneWidget);
  });

  testWidgets('a frame whose row cannot be read says so', (tester) async {
    await _pump(tester, opener(7), unreachable: true);
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(FrameDetailDialog), findsNothing);
    expect(find.text('Could not read the frame'), findsOneWidget);
    expect(find.textContaining('host did not answer'), findsOneWidget);
  });

  testWidgets(
      "a linked client's inspector says why the imaging computer rejected "
      'the frame', (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = _Host(_record());
    when(() => host.eventStream).thenAnswer((_) => const Stream.empty());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        inMemoryDatabaseOverride(),
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        backendProvider.overrideWith(
          (ref) => _LinkedBackendNotifier(ref, host),
        ),
        imagingRecordsProvider.overrideWith((ref) => _Records(_frame())),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(body: Center(child: opener(7))),
      ),
    ));
    await tester.pump();
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(FrameDetailDialog), findsOneWidget);
    expect(find.text('Why did this fail?'), findsOneWidget);
    expect(find.text('Cloud passage'), findsOneWidget);
  });
}
