import 'package:flutter/widgets.dart' show Key;
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/flat_wizard/widgets/flat_preview_panel.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../harness/harness.dart';

class _SeededWizard extends FlatWizardNotifier {
  _SeededWizard(super.ref) {
    // ignore: invalid_use_of_protected_member
    state = state.copyWith(
      filterSettings: const [
        FlatFilterSettings(
          filterName: 'L',
          filterPosition: 0,
          calibratedExposure: 0.0015,
        ),
        FlatFilterSettings(
          filterName: 'Ha',
          filterPosition: 1,
          calibratedExposure: 12.34,
        ),
      ],
      mode: FlatWizardMode.batch,
      showAduGraph: false,
    );
  }
}

class _Finding extends FlatWizardNotifier {
  _Finding(super.ref) {
    // ignore: invalid_use_of_protected_member
    state = state.copyWith(
      isCapturing: true,
      isExposing: false,
      statusMessage: 'Finding the exposure for Ha',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a 1.5 ms flat reads in milliseconds, not 0.00 s',
      (tester) async {
    await pumpAppScreen(
      tester,
      const FlatPreviewPanel(),
      settle: false,
      extraOverrides: [
        flatWizardProvider.overrideWith((ref) => _SeededWizard(ref)),
      ],
    );
    await tester.pump();

    expect(find.textContaining('1.5'), findsWidgets);
    expect(find.textContaining('ms'), findsWidgets);
    expect(find.textContaining('0.00'), findsNothing);
    expect(find.textContaining('12.34 s', skipOffstage: false), findsOneWidget);
    expect(find.textContaining('12.3400', skipOffstage: false), findsNothing);
  });

  testWidgets('between exposures the run names its stage, with a timer',
      (tester) async {
    await pumpAppScreen(
      tester,
      const FlatPreviewPanel(),
      settle: false,
      extraOverrides: [
        flatWizardProvider.overrideWith((ref) => _Finding(ref)),
      ],
    );
    await tester.pump();

    expect(find.text('Finding the exposure for Ha'), findsOneWidget);
    expect(find.byKey(const Key('flat-activity-timer')), findsOneWidget);
  });
}
