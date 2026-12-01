// The Pier readout in Imaging → Mount says the side of pier the mount reports,
// and is absent — not a dash — when the mount does not report one.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/tabs/mount_tab.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../../harness/harness.dart';

class _TrackingMountNotifier extends MountStateNotifier {
  _TrackingMountNotifier(super.ref, PierSide sideOfPier) {
    // ignore: invalid_use_of_protected_member
    state = MountState(
      connectionState: DeviceConnectionState.connected,
      deviceId: 'simulator:mount:0',
      deviceName: 'Simulated Mount',
      isParked: false,
      isTracking: true,
      sideOfPier: sideOfPier,
    );
  }
}

Future<void> _pump(WidgetTester tester, PierSide sideOfPier) async {
  await pumpAppScreen(
    tester,
    const MountTab(),
    settle: false,
    extraOverrides: <Override>[
      mountStateProvider
          .overrideWith((ref) => _TrackingMountNotifier(ref, sideOfPier)),
    ],
  );
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  testWidgets('a reported side of pier is shown', (tester) async {
    await _pump(tester, PierSide.west);

    expect(find.text('PIER'), findsOneWidget);
    expect(find.text('West'), findsOneWidget);
  });

  testWidgets('an unreported side of pier leaves no dash behind',
      (tester) async {
    await _pump(tester, PierSide.unknown);

    expect(find.text('PIER'), findsNothing);
    // The status readout beside it still renders.
    expect(find.text('STATUS'), findsOneWidget);
    expect(find.text('Ready'), findsOneWidget);
  });
}
