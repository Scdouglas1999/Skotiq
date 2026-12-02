import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_app/screens/settings/widgets/predictive_af_settings.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;
import '../../../../skotiq_core/test/harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _SwappableBackendNotifier extends BackendNotifier {
  _SwappableBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }

  void switchTo(SkotiqBackend backend) => state = backend;
}

Map<String, dynamic> _settingsResponse({
  List<Map<String, dynamic>> models = const [],
}) =>
    {
      'config': const PredictiveAfConfig().toJson(),
      'models': models,
    };

Finder _fieldWithText(String text) => find.byWidgetPredicate(
      (widget) => widget is TextFormField && widget.controller?.text == text,
    );

Future<void> _submit(
  WidgetTester tester,
  String oldValue,
  String newValue,
) async {
  final field = _fieldWithText(oldValue);
  expect(field, findsOneWidget);
  await tester.enterText(field, newValue);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  registerFallbackValue(<String, dynamic>{});

  testWidgets('failed numeric save is awaited and rolls back without leaking',
      (tester) async {
    final backend = _MockNetworkBackend();
    when(backend.host.focusModels.getPredictiveAfSettings).thenAnswer(
      (_) async => _settingsResponse(),
    );
    when(
      () => backend.host.focusModels.updatePredictiveAfConfig(any()),
    ).thenAnswer((_) async => throw StateError('write failed'));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          backendProvider.overrideWith(
            (ref) => _SwappableBackendNotifier(ref, backend),
          ),
          activeEquipmentProfileProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: PredictiveAfSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _submit(tester, '0.8', '0.9');
    await tester.pumpAndSettle();

    expect(_fieldWithText('0.8'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('queued config write is discarded when imaging host changes',
      (tester) async {
    final hostA = _MockNetworkBackend();
    final hostB = _MockNetworkBackend();
    final firstWrite = Completer<void>();
    var hostAWrites = 0;
    when(hostA.host.focusModels.getPredictiveAfSettings).thenAnswer(
      (_) async => _settingsResponse(),
    );
    when(hostB.host.focusModels.getPredictiveAfSettings).thenAnswer(
      (_) async => _settingsResponse(),
    );
    when(() => hostA.host.focusModels.updatePredictiveAfConfig(any()))
        .thenAnswer((_) {
      hostAWrites++;
      return hostAWrites == 1 ? firstWrite.future : Future<void>.value();
    });
    late _SwappableBackendNotifier backendNotifier;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          backendProvider.overrideWith((ref) {
            backendNotifier = _SwappableBackendNotifier(ref, hostA);
            return backendNotifier;
          }),
          activeEquipmentProfileProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: PredictiveAfSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _submit(tester, '0.8', '0.9');
    expect(hostAWrites, 1);
    await _submit(tester, '200', '300');

    backendNotifier.switchTo(hostB);
    await tester.pump();
    await tester.pump();
    firstWrite.complete();
    await tester.pump();
    await tester.pump();

    expect(hostAWrites, 1);
    verifyNever(() => hostB.host.focusModels.updatePredictiveAfConfig(any()));
    expect(tester.takeException(), isNull);
  });

  testWidgets('learned model actions fit a phone-width settings page', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final backend = _MockNetworkBackend();
    final model = FilterFocusModel(
      uuid: 'model-1',
      equipmentProfileId: 7,
      filterName: 'Hydrogen alpha narrowband filter',
      filterIndex: 1,
      slopeStepsPerC: 123.4,
      focusOffsetRelativeToLum: 50,
      interceptAtReferenceTemp: 12000,
      referenceTempCelsius: 0,
      lastTrainedAt: DateTime.utc(2026, 7, 1),
      trainingRunCount: 12,
      confidenceScore: 0.923,
      lastUsedAt: DateTime.utc(2026, 7, 2),
      samples: const [],
      maxTrainingSamples: 50,
      consecutiveBadPredictions: 0,
      accumulatedDriftSteps: 0,
    );
    when(backend.host.focusModels.getPredictiveAfSettings).thenAnswer(
      (_) async => _settingsResponse(models: [model.toWireJson()]),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          backendProvider.overrideWith(
            (ref) => _SwappableBackendNotifier(ref, backend),
          ),
          activeEquipmentProfileProvider.overrideWithValue(
            const EquipmentProfileModel(id: 7, name: 'Phone rig'),
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: SettingsFormScope(
                narrow: true, child: PredictiveAfSettingsPage()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Re-train'), findsOneWidget);
    // An inline caption action is a small ghost button.
    expect(
      tester
          .widget<SkotiqButton>(find.widgetWithText(SkotiqButton, 'Re-train'))
          .variant,
      ButtonVariant.ghost,
    );
    expect(find.byIcon(LucideIcons.download), findsOneWidget);

    // Re-training asks first: the confirm is primary, its dismissal ghost.
    await tester.ensureVisible(find.widgetWithText(SkotiqButton, 'Re-train'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SkotiqButton, 'Re-train'));
    await tester.pumpAndSettle();
    expect(find.textContaining('focus model?'), findsOneWidget);
    ButtonVariant role(String label) => tester
        .widget<SkotiqButton>(find.widgetWithText(SkotiqButton, label).last)
        .variant;
    expect(find.widgetWithText(SkotiqButton, 'Re-train'), findsNWidgets(2));
    expect(role('Re-train'), ButtonVariant.primary);
    expect(role('Cancel'), ButtonVariant.ghost);
    await tester.tap(find.widgetWithText(SkotiqButton, 'Cancel').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('focus models that cannot load offer a secondary Retry',
      (tester) async {
    final backend = _MockNetworkBackend();
    final answer = Completer<Map<String, dynamic>>();
    when(backend.host.focusModels.getPredictiveAfSettings)
        .thenAnswer((_) => answer.future);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          backendProvider.overrideWith(
            (ref) => _SwappableBackendNotifier(ref, backend),
          ),
          activeEquipmentProfileProvider.overrideWithValue(
            const EquipmentProfileModel(id: 7, name: 'Phone rig'),
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: SettingsFormScope(
                narrow: true, child: PredictiveAfSettingsPage()),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    answer.completeError(StateError('host offline'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not load focus models'), findsOneWidget);
    // Retry beside an error is secondary.
    expect(
      tester
          .widget<SkotiqButton>(find.widgetWithText(SkotiqButton, 'Retry'))
          .variant,
      ButtonVariant.secondary,
    );
  });
}
