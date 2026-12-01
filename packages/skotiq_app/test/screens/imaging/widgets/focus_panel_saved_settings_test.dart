// The Imaging focus panel's Run Autofocus runs from the saved autofocus
// settings, as Tonight and the focus-model card do: the saved binning, once
// the panel's own edits are saved.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/focus_panel.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../harness/harness.dart';

class _AutofocusBackend extends DisconnectedBackend {
  AutofocusRequest? request;

  @override
  Future<AutofocusResult> autofocusStart(AutofocusRequest request) async {
    this.request = request;
    return const AutofocusResult(
      bestPosition: 1200,
      bestHfr: 1.8,
      focusData: [],
      method: 'Hyperbolic',
      timestamp: 1,
      curveFitQuality: 0.95,
      backlashApplied: false,
    );
  }
}

class _Backend extends BackendNotifier {
  _Backend(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

class _Settings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState(
        useFilterFocusOffsets: false,
        afBinning: 2,
      );
}

/// Panel edits whose save the test finishes by hand.
class _SlowSaves extends FocusSettingsNotifier {
  _SlowSaves(super.ref, this._saves);

  final Completer<void> _saves;

  @override
  Future<void> get saved => _saves.future;
}

Future<(_AutofocusBackend, HarnessHandle)> _pump(
  WidgetTester tester, {
  Completer<void>? saves,
}) async {
  final backend = _AutofocusBackend();
  final handle = await pumpAppScreen(
    tester,
    const FocusPanel(colors: SkotiqColors.dark),
    size: const Size(420, 1600),
    registerTearDown: false,
    extraOverrides: [
      backendProvider.overrideWith((ref) => _Backend(ref, backend)),
      appSettingsProvider.overrideWith(_Settings.new),
      if (saves != null)
        focusSettingsProvider.overrideWith((ref) => _SlowSaves(ref, saves)),
      focuserBacklashOfferProvider.overrideWithValue(false),
    ],
  );
  final container = handle.container;
  await container.read(appSettingsProvider.future);
  container.read(cameraStateProvider.notifier)
    ..setConnecting('camera-1', 'Camera')
    ..setConnected();
  container.read(focuserStateProvider.notifier)
    ..setConnecting('focuser-1', 'Focuser')
    ..setConnected(isAbsolute: true, maxPosition: 50000)
    ..updatePosition(12000);
  await tester.pumpAndSettle();
  return (backend, handle);
}

/// The device service runs timers of its own; they stop with its container.
Future<void> _end(WidgetTester tester, HarnessHandle handle) async {
  await tester.pumpWidget(const SizedBox.shrink());
  handle.container.dispose();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('the run takes the saved binning', (tester) async {
    final (backend, handle) = await _pump(tester);
    await tester.tap(find.text('Run Autofocus'));
    await tester.pumpAndSettle();
    expect(backend.request?.binning, 2);
    await _end(tester, handle);
  });

  testWidgets('the run waits for panel edits still being saved',
      (tester) async {
    final saves = Completer<void>();
    final (backend, handle) = await _pump(tester, saves: saves);
    await tester.tap(find.text('Run Autofocus'));
    await tester.pumpAndSettle();
    expect(backend.request, isNull);
    saves.complete();
    await tester.pumpAndSettle();
    expect(backend.request, isNotNull);
    await _end(tester, handle);
  });
}
