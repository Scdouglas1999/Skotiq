import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/planetarium/widgets/lists_tab.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../../../skotiq_core/test/harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbackValue(<String, dynamic>{});
  });

  final now = DateTime.utc(2026, 7, 13);
  final list = ObservingList(
    id: 4,
    name: 'Winter targets',
    sortOrder: 0,
    createdAt: now,
    updatedAt: now,
  );
  final item = ObservingListItem(
    id: 8,
    listId: 4,
    objectName: 'Orion Nebula',
    catalogId: 'M"42',
    ra: 5.588,
    dec: -5.391,
    sortOrder: 0,
    addedAt: now,
  );
  final andromeda = ObservingListItem(
    id: 9,
    listId: 4,
    objectName: 'Andromeda Galaxy',
    catalogId: 'M31',
    ra: 0.712,
    dec: 41.269,
    sortOrder: 1,
    addedAt: now,
  );

  void expectListTargets(Sequence? saved) {
    expect(saved, isNotNull);
    expect(saved!.name, 'Winter targets');
    final targets = saved.childrenOf(saved.rootNodeId!);
    expect(targets.map((n) => n.name), ['Orion Nebula', 'Andromeda Galaxy']);
    final orion = targets.first as TargetHeaderNode;
    expect(orion.targetName, 'Orion Nebula');
    expect(orion.raHours, 5.588);
    expect(orion.decDegrees, -5.391);
    expect((targets.last as TargetHeaderNode).decDegrees, 41.269);
  }

  Future<void> pumpList(
    WidgetTester tester,
    NetworkBackend backend, {
    List<ObservingListItem>? items,
    bool phone = false,
    bool showSelector = false,
    SequenceRepository? repository,
  }) async {
    if (phone) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 932);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          observingListsProvider.overrideWith(
            (ref) => Stream.value([list]),
          ),
          observingListItemsProvider.overrideWith(
            (ref, listId) => Stream.value(items ?? [item]),
          ),
          activeObservingListIdProvider.overrideWith(
            (ref) => showSelector ? null : list.id,
          ),
          if (repository != null)
            sequenceRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: SizedBox(
              width: double.infinity,
              height: 700,
              child: ListsTab(colors: SkotiqColors.dark),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The host's save-full route: parse the document and save it through the
  /// host's repository, as `handleSaveFullSequence` does.
  Future<int> hostSaveFull(SequenceRepository hostRepo, Map sequence) =>
      hostRepo.saveSequence(
        SequenceFileService().parseFromMap(Map<String, dynamic>.from(sequence)),
      );

  testWidgets('a linked export saves a sequence the host can open',
      (tester) async {
    final hostDb = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(hostDb.close);
    final hostRepo = LocalSequenceRepository(hostDb.sequencesDao);
    final backend = _MockNetworkBackend();
    when(
      () => backend.host.sequences.saveFullSequence(
        any(),
        isTemplate: any(named: 'isTemplate'),
        databaseId: any(named: 'databaseId'),
      ),
    ).thenAnswer(
      (call) => hostSaveFull(hostRepo, call.positionalArguments.first as Map),
    );

    await pumpList(tester, backend, items: [item, andromeda]);
    await tester.tap(find.byTooltip('Export to Sequence'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Created sequence'), findsOneWidget);
    final saved = await tester.runAsync(() async {
      final summaries = await hostRepo.loadSequenceSummaries();
      return hostRepo.loadSequence(summaries.single.id);
    });
    expectListTargets(saved);
  });

  testWidgets('a local export saves a sequence that opens', (tester) async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LocalSequenceRepository(db.sequencesDao);

    await pumpList(
      tester,
      _MockNetworkBackend(),
      items: [item, andromeda],
      repository: repo,
    );
    await tester.tap(find.byTooltip('Export to Sequence'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Created sequence'), findsOneWidget);
    final saved = await tester.runAsync(() async {
      final summaries = await repo.loadSequenceSummaries();
      return repo.loadSequence(summaries.single.id);
    });
    expectListTargets(saved);
  });

  testWidgets('a refused save reports it', (tester) async {
    final backend = _MockNetworkBackend();
    when(
      () => backend.host.sequences.saveFullSequence(
        any(),
        isTemplate: any(named: 'isTemplate'),
        databaseId: any(named: 'databaseId'),
      ),
    ).thenThrow(StateError('host write failed'));

    await pumpList(tester, backend);
    await tester.tap(find.byTooltip('Export to Sequence'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not create sequence'), findsOneWidget);
  });

  testWidgets('phone users can remove an item without mouse hover',
      (tester) async {
    final backend = _MockNetworkBackend();
    when(() => backend.removeObservingListItem(item.id))
        .thenAnswer((_) async {});
    when(() => backend.getListedCatalogIds()).thenAnswer((_) async => {});
    when(
      () => backend.getListedCatalogIds(listId: any(named: 'listId')),
    ).thenAnswer((_) async => {});

    await pumpList(tester, backend, phone: true);

    expect(find.byTooltip('Remove from list'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove from list'));
    await tester.pump();

    verify(() => backend.removeObservingListItem(item.id)).called(1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed list creation stays open and explains the failure',
      (tester) async {
    final backend = _MockNetworkBackend();
    when(
      () => backend.createObservingList(
        name: any(named: 'name'),
        description: any(named: 'description'),
      ),
    ).thenThrow(StateError('host rejected list'));

    await pumpList(tester, backend, showSelector: true);
    await tester.tap(find.byTooltip('Create new list'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'List name'),
      'Launch targets',
    );
    // The dialog's confirm is primary, its dismissal ghost.
    ButtonVariant role(String label) => tester
        .widget<SkotiqButton>(find.widgetWithText(SkotiqButton, label).last)
        .variant;
    expect(role('Create'), ButtonVariant.primary);
    expect(role('Cancel'), ButtonVariant.ghost);
    await tester.tap(find.widgetWithText(SkotiqButton, 'Create'));
    await tester.pumpAndSettle();

    expect(find.text('Create observing list'), findsOneWidget);
    expect(find.textContaining('host rejected list'), findsOneWidget);
  });
}
