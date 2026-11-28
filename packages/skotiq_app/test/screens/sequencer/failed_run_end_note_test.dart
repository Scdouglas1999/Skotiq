// A run that failed while guiding stopped the guiding it started; the host's
// log said so and the phone showed only "Sequence failed". The failed run's
// banner says what its end did.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/sequencer_screen.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/pump_app_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets("a failed run's banner says the run's guiding was stopped",
      (tester) async {
    final handle = await pumpAppScreen(
      tester,
      const SequencerScreen(),
      size: const Size(390, 800),
    );
    handle.container.read(runRecordProvider.notifier)
      ..setLifecycle(SequenceExecutionState.failed)
      ..updateProgress(message: 'The run was ended by its exposure trigger')
      ..setEndNote('Guiding stopped because the run failed');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final banner = tester.widget<SkotiqBanner>(find.byType(SkotiqBanner));
    expect(banner.message, contains('Guiding stopped because the run failed'));
  });
}
