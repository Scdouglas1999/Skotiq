// The jog pad must SLEW while held, not fire a single pulse guide on tap: a
// pulse is about four arcseconds at guide rate, invisible on the RA/Dec
// readout, and a 2 s press-and-hold produces exactly one.
//
// These tests drive the Mount tab's real move pad with pointer down/up gestures
// and assert on the backend calls, so restoring pulseGuide-on-tap fails them.

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/services/command_action_result.dart';
import 'package:skotiq_app/widgets/mount/mount_jog.dart';
import 'package:skotiq_app/widgets/mount/mount_move_pad.dart';
import 'package:skotiq_app/services/mount_command_service.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import '../../harness/harness.dart';

const _mountId = 'simulator:mount:0';

/// What the Mount tab says when the pad is gated off by a parked mount.
const _parkedReason = 'The mount is parked';

class _ConnectedMountNotifier extends MountStateNotifier {
  _ConnectedMountNotifier(super.ref, {bool parked = false}) {
    // ignore: invalid_use_of_protected_member
    state = MountState(
      connectionState: DeviceConnectionState.connected,
      deviceId: _mountId,
      deviceName: 'Simulated Mount',
      isParked: parked,
      isTracking: !parked,
      trackingRate: TrackingRate.sidereal,
      canSetTrackingRate: true,
    );
  }

  /// Drop the connection, which is what removes the pad from [_PadHost] while
  /// the rest of the app (and its providers) keep running.
  void goOffline() {
    // ignore: invalid_use_of_protected_member
    state = const MountState(
      connectionState: DeviceConnectionState.disconnected,
    );
  }
}

/// Records the axis traffic the pad produces. Everything else on the backend
/// contract is irrelevant here and throws loudly if reached.
class _RecordingBackend implements DeviceBackend {
  final List<({String deviceId, int axis, double rate, int? rateIndex})>
      moveAxisCalls = [];

  @override
  Future<void> mountMoveAxis(
    String deviceId,
    int axis,
    double rate, {
    int? rateIndex,
  }) async {
    // Recorded, not asserted: this can run from an async continuation outside
    // the test's expect zone, where a matcher throws "Guarded function
    // conflict" instead of failing the test.
    moveAxisCalls.add(
        (deviceId: deviceId, axis: axis, rate: rate, rateIndex: rateIndex));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
      '${invocation.memberName} not used in this test');
}

class _NoDeviceService implements DeviceService {
  @override
  Future<void> runManualCommand(
    RigActivity command,
    Future<void> Function() send,
  ) =>
      send();

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
      '${invocation.memberName} not used in this test');
}

/// Records the guide pulses the pulse-fallback issues.
class _RecordingMountCommands extends MountCommandService {
  _RecordingMountCommands(super.ref, DeviceBackend backend)
      : super(backend: backend, deviceService: _NoDeviceService());

  final List<({String direction, int durationMs})> pulseCalls = [];
  int abortCalls = 0;

  /// A pulse returns when it is over, as the host's guide pulse does.
  bool pulsesLastTheirLength = false;

  @override
  Future<CommandActionResult> abortSlew({bool showFeedback = true}) async {
    abortCalls++;
    return CommandActionResult.ok;
  }

  @override
  Future<CommandActionResult> pulseGuide(
    String direction, {
    int durationMs = 500,
  }) async {
    pulseCalls.add((direction: direction, durationMs: durationMs));
    if (pulsesLastTheirLength) {
      await Future<void>.delayed(Duration(milliseconds: durationMs));
    }
    return CommandActionResult.ok;
  }
}

class _Recorders {
  _Recorders(this.backend, this.commands, this.container);
  final _RecordingBackend backend;
  final _RecordingMountCommands commands;
  final ProviderContainer container;

  List<({String deviceId, int axis, double rate, int? rateIndex})>
      get moveAxisCalls => backend.moveAxisCalls;
  List<({String direction, int durationMs})> get pulseCalls =>
      commands.pulseCalls;
}

/// Hosts the pad the way the Mount tab does: gone while the mount is not
/// connected, gated off while it is parked.
class _PadHost extends ConsumerWidget {
  const _PadHost();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mount = ref.watch(mountStateProvider);
    if (mount.connectionState != DeviceConnectionState.connected) {
      return const SizedBox.shrink();
    }
    final caps = ref.watch(mountCapabilitiesProvider(_mountId));
    return Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: 276,
        child: MountMovePad(
          isEnabled: !mount.isParked,
          disabledReason: mount.isParked ? _parkedReason : null,
          deviceId: mount.deviceId,
          capabilities: caps.valueOrNull,
          capabilitiesLoading: caps.isLoading,
        ),
      ),
    );
  }
}

Future<_Recorders> _pump(
  WidgetTester tester,
  MountCapabilities? capabilities, {
  bool parked = false,
}) async {
  final backend = _RecordingBackend();
  final handle = await pumpAppScreen(
    tester,
    const _PadHost(),
    extraOverrides: [
      mountStateProvider
          .overrideWith((ref) => _ConnectedMountNotifier(ref, parked: parked)),
      mountCapabilitiesProvider(_mountId)
          .overrideWith((_) async => capabilities),
      deviceBackendProvider.overrideWithValue(backend),
      mountCommandServiceProvider
          .overrideWith((ref) => _RecordingMountCommands(ref, backend)),
    ],
    settle: false,
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 20));
  return _Recorders(
    backend,
    handle.container.read(mountCommandServiceProvider)
        as _RecordingMountCommands,
    handle.container,
  );
}

/// The east arrow, which the audit pressed.
Finder get _eastButton => find.byKey(mountJogButtonKey('east'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const slewCapable = MountCapabilities(
    canMoveAxis: true,
    canPulseGuide: true,
    moveRates: [MountMoveRate(minDegS: 0, maxDegS: 4)],
  );

  testWidgets('holding an arrow slews the axis and releasing stops it',
      (tester) async {
    final backend = await _pump(tester, slewCapable);

    final gesture = await tester.startGesture(tester.getCenter(_eastButton));
    await tester.pump(const Duration(milliseconds: 50));

    expect(backend.pulseCalls, isEmpty,
        reason: 'an arrow pad must slew, not fire a guide pulse');
    expect(backend.moveAxisCalls, hasLength(1));
    expect(backend.moveAxisCalls.single.deviceId, _mountId);
    // East is the primary axis in the positive direction.
    expect(backend.moveAxisCalls.single.axis, 0);
    expect(backend.moveAxisCalls.single.rate, greaterThan(0));

    // Still moving two seconds in: a single 500 ms pulse would be long over.
    await tester.pump(const Duration(seconds: 2));
    expect(backend.moveAxisCalls, hasLength(1));

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));

    expect(backend.moveAxisCalls, hasLength(2));
    expect(backend.moveAxisCalls.last.axis, 0);
    expect(backend.moveAxisCalls.last.rate, 0.0,
        reason: 'releasing must stop the axis');
  });

  testWidgets('the jog speed selector is what sets the slew rate',
      (tester) async {
    final backend = await _pump(tester, slewCapable);

    // Default is the centering speed.
    var gesture = await tester.startGesture(tester.getCenter(_eastButton));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      backend.moveAxisCalls.first.rate,
      closeTo(4 * kSiderealDegPerSec, 1e-9),
    );
    backend.moveAxisCalls.clear();

    await _pickRate(tester, '64×');

    gesture = await tester.startGesture(tester.getCenter(_eastButton));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      backend.moveAxisCalls.first.rate,
      closeTo(64 * kSiderealDegPerSec, 1e-9),
    );
  });

  testWidgets('north and south drive the secondary axis with opposite signs',
      (tester) async {
    final backend = await _pump(tester, slewCapable);

    var gesture = await tester
        .startGesture(tester.getCenter(find.byKey(mountJogButtonKey('north'))));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 20));

    gesture = await tester
        .startGesture(tester.getCenter(find.byKey(mountJogButtonKey('south'))));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 20));

    expect(backend.moveAxisCalls[0].axis, 1);
    expect(backend.moveAxisCalls[0].rate, greaterThan(0));
    expect(backend.moveAxisCalls[1].rate, 0.0);
    expect(backend.moveAxisCalls[2].axis, 1);
    expect(backend.moveAxisCalls[2].rate, lessThan(0));
    expect(backend.moveAxisCalls[3].rate, 0.0);
  });

  testWidgets('a held jog is stopped by the watchdog rather than running on',
      (tester) async {
    final backend = await _pump(tester, slewCapable);

    final gesture = await tester.startGesture(tester.getCenter(_eastButton));
    await tester.pump(const Duration(milliseconds: 50));
    expect(backend.moveAxisCalls, hasLength(1));

    await tester.pump(kMountJogMaxHold + const Duration(seconds: 1));
    await tester.pump();

    expect(backend.moveAxisCalls.last.rate, 0.0,
        reason: 'a MoveAxis with no matching stop drives into the pier');

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('tearing the pad down mid-press still stops the axis',
      (tester) async {
    final backend = await _pump(tester, slewCapable);

    await tester.startGesture(tester.getCenter(_eastButton));
    await tester.pump(const Duration(milliseconds: 50));
    expect(backend.moveAxisCalls, hasLength(1));

    // The pad leaving the tree (here: the mount dropping its connection, but
    // equally a layout change or a navigation) must not leave the axis running.
    (backend.container.read(mountStateProvider.notifier)
            as _ConnectedMountNotifier)
        .goOffline();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(backend.moveAxisCalls.last.rate, 0.0);
  });

  testWidgets('a mount with no MoveAxis repeats guide pulses and says so',
      (tester) async {
    final backend = await _pump(
      tester,
      const MountCapabilities(
        canPulseGuide: true,
        minPulseGuideMs: 1.0,
        maxPulseGuideMs: 8000.0,
      ),
    );

    expect(
      find.textContaining('Guide pulses'),
      findsOneWidget,
      reason: 'a pad that guide-pulses must not look like a slew pad',
    );
    expect(find.byKey(mountJogRateKey), findsNothing);

    final gesture = await tester.startGesture(tester.getCenter(_eastButton));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 600));

    expect(backend.moveAxisCalls, isEmpty);
    expect(
      backend.pulseCalls.length,
      greaterThan(1),
      reason: 'holding must keep pulsing, not fire once and stop',
    );
    expect(backend.pulseCalls.first.direction, 'east');

    // ...and releasing must actually end the train.
    final afterRelease = backend.pulseCalls.length;
    await tester.pump(const Duration(milliseconds: 1200));
    expect(backend.pulseCalls.length, afterRelease);
  });

  testWidgets('held guide pulses follow each other without a gap',
      (tester) async {
    final backend = await _pump(
      tester,
      const MountCapabilities(
        canPulseGuide: true,
        minPulseGuideMs: 1.0,
        maxPulseGuideMs: 8000.0,
      ),
    );
    backend.commands.pulsesLastTheirLength = true;

    final gesture = await tester.startGesture(tester.getCenter(_eastButton));
    for (var i = 0; i < 41; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 1200));

    // Two seconds held: four 500 ms pulses back to back, not one every
    // second.
    expect(backend.pulseCalls.length, greaterThanOrEqualTo(4));
  });

  testWidgets('a screen-reader tap jogs and then stops on its own',
      (tester) async {
    // Assistive tech cannot hold a button down, so the semantics tap action has
    // to perform a bounded nudge — including its own release.
    final semantics = tester.ensureSemantics();
    final backend = await _pump(tester, slewCapable);

    final node = tester.getSemantics(find.bySemanticsLabel('East'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    // RendererBinding.rootPipelineOwner exposes no semanticsOwner to drive an
    // action through on the Flutter version this repo pins.
    // ignore: deprecated_member_use
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      node.id,
      SemanticsAction.tap,
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(backend.moveAxisCalls, hasLength(1));
    expect(backend.moveAxisCalls.single.rate, greaterThan(0));

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(backend.moveAxisCalls, hasLength(2));
    expect(backend.moveAxisCalls.last.rate, 0.0);

    semantics.dispose();
  });

  testWidgets('a mount that can do neither disables the pad and explains',
      (tester) async {
    final backend = await _pump(tester, const MountCapabilities());

    expect(
      find.textContaining('neither axis moves nor guide pulses'),
      findsOneWidget,
    );

    final gesture = await tester.startGesture(tester.getCenter(_eastButton));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));

    expect(backend.moveAxisCalls, isEmpty);
    expect(backend.pulseCalls, isEmpty);
  });

  testWidgets('a keyboard activation sends one bounded nudge, never a hold',
      (tester) async {
    final backend = await _pump(tester, slewCapable);

    // Focus the east arrow the way Tab would, then press Enter.
    final detector = tester.widget<FocusableActionDetector>(
      find.descendant(
        of: _eastButton,
        matching: find.byType(FocusableActionDetector),
      ),
    );
    detector.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 50));

    expect(backend.moveAxisCalls, hasLength(1));
    expect(backend.moveAxisCalls.single.rate, greaterThan(0));

    // No key-up is needed: the nudge releases itself.
    await tester.pump(kMountJogNudge + const Duration(milliseconds: 50));
    await tester.pump();
    expect(backend.moveAxisCalls, hasLength(2));
    expect(backend.moveAxisCalls.last.rate, 0.0,
        reason: 'a keyboard press must never leave an axis moving');
  });

  testWidgets('Stop all motion releases a held arrow', (tester) async {
    final backend = await _pump(tester, slewCapable);

    final gesture = await tester.startGesture(tester.getCenter(_eastButton));
    await tester.pump(const Duration(milliseconds: 50));
    expect(backend.moveAxisCalls, hasLength(1));

    // A second pointer on STOP while the first still holds the arrow.
    await tester.tap(find.byKey(mountJogStopKey));
    await tester.pump(const Duration(milliseconds: 50));

    expect(backend.moveAxisCalls.last.rate, 0.0);
    expect(backend.commands.abortCalls, 1,
        reason: 'Stop all motion also aborts any slew');
    expect(find.bySemanticsLabel('Stop all motion'), findsOneWidget);

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));
  });

  // A parked mount refuses every move command, so the pad is gated off — and
  // says so. Being inert is correct; being inert and mute (identical pixels, no
  // tooltip change, no toast, no log line) is the defect.
  group('parked mount', () {
    testWidgets('says why the arrows are inert instead of looking live',
        (tester) async {
      await _pump(tester, slewCapable, parked: true);

      expect(find.text(_parkedReason), findsOneWidget,
          reason: 'the pad must state the reason it cannot move');

      final tooltip = tester.widget<Tooltip>(_eastButton);
      expect(tooltip.message, _parkedReason,
          reason: 'a "Hold to slew E" tooltip over an inert arrow is a lie');

      // The whole pad dims, not just the icon colour: textPrimary -> textMuted
      // is not readable as "disabled" on the dark theme.
      final veil = tester.widget<Opacity>(find.byKey(mountJogDisabledVeilKey));
      expect(veil.opacity, lessThan(1.0));
    });

    testWidgets('answers a press instead of swallowing it', (tester) async {
      final backend = await _pump(tester, slewCapable, parked: true);

      final gesture = await tester.startGesture(tester.getCenter(_eastButton));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await tester.pump();

      expect(backend.moveAxisCalls, isEmpty,
          reason: 'a parked mount must not be commanded to move');
      expect(backend.pulseCalls, isEmpty);
      expect(find.text(_parkedReason), findsWidgets,
          reason: 'the press must surface the reason, not vanish');
      expect(find.byType(SnackBar), findsOneWidget);
    });

    testWidgets('unparking restores the live pad', (tester) async {
      final backend = await _pump(tester, slewCapable);

      expect(find.byKey(mountJogDisabledVeilKey), findsNothing);
      expect(find.text(_parkedReason), findsNothing);

      final gesture = await tester.startGesture(tester.getCenter(_eastButton));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.moveAxisCalls, isNotEmpty);
    });
  });

  testWidgets('a rate the driver names selects it by index with the move',
      (tester) async {
    final backend = await _pump(
      tester,
      const MountCapabilities(
        canMoveAxis: true,
        moveRates: [
          MountMoveRate(label: 'Guide', index: 0),
          MountMoveRate(label: 'Centering', index: 1),
          MountMoveRate(label: 'Find', index: 2),
          MountMoveRate(label: 'Max', index: 3),
        ],
      ),
    );
    expect(find.text('Centering'), findsOneWidget,
        reason: 'the pad starts on the centering rate, never Max');

    await _pickRate(tester, 'Find');
    final gesture = await tester
        .startGesture(tester.getCenter(find.byKey(mountJogButtonKey('west'))));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));

    expect(backend.moveAxisCalls.first.axis, 0);
    expect(backend.moveAxisCalls.first.rate, lessThan(0));
    expect(backend.moveAxisCalls.first.rateIndex, 2);
  });

  // The native LX200/OnStep, iOptron and Sky-Watcher drivers move only at
  // a rate selected for that start, so every start carries its index, and
  // the watchdog's stop reaches the axis with rate 0 and no index.
  group('native serial mount rates', () {
    const sidereal = kSiderealDegPerSec;
    final natives = <String, MountCapabilities>{
      'OnStep': const MountCapabilities(
        canMoveAxis: true,
        moveRates: [
          MountMoveRate(
              label: 'Centering',
              minDegS: 8 * sidereal,
              maxDegS: 8 * sidereal,
              index: 0),
          MountMoveRate(
              label: 'Find',
              minDegS: 20 * sidereal,
              maxDegS: 20 * sidereal,
              index: 1),
          MountMoveRate(label: 'Slew', index: 2),
        ],
      ),
      'Meade': const MountCapabilities(
        canMoveAxis: true,
        moveRates: [
          MountMoveRate(label: 'Guide', index: 0),
          MountMoveRate(label: 'Center', index: 1),
          MountMoveRate(label: 'Move', index: 2),
          MountMoveRate(label: 'Slew', index: 3),
        ],
      ),
      'iOptron': MountCapabilities(
        canMoveAxis: true,
        moveRates: [
          for (final (i, m) in [1, 2, 8, 16, 64, 128, 256, 512].indexed)
            MountMoveRate(
                label: 'Rate ${i + 1}',
                minDegS: m * sidereal,
                maxDegS: m * sidereal,
                index: i),
          const MountMoveRate(label: 'Max', index: 8),
        ],
      ),
      'Sky-Watcher': const MountCapabilities(
        canMoveAxis: true,
        moveRates: [MountMoveRate(minDegS: 0, maxDegS: 128 * sidereal)],
      ),
    };
    for (final MapEntry(key: name, value: capabilities) in natives.entries) {
      testWidgets('$name: each start names its rate and the watchdog stops',
          (tester) async {
        final backend = await _pump(tester, capabilities);
        final named = capabilities.moveRates.first.index != null;

        for (var press = 0; press < 2; press++) {
          final gesture =
              await tester.startGesture(tester.getCenter(_eastButton));
          await tester.pump(const Duration(milliseconds: 50));
          await gesture.up();
          await tester.pump(const Duration(milliseconds: 50));
        }
        final starts = [
          for (final call in backend.moveAxisCalls)
            if (call.rate != 0) call
        ];
        expect(starts, hasLength(2));
        for (final start in starts) {
          expect(start.rateIndex, named ? isNotNull : isNull);
          expect(start.axis, 0);
          expect(start.rate, greaterThan(0));
        }
        backend.moveAxisCalls.clear();

        final held = await tester.startGesture(tester.getCenter(_eastButton));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(kMountJogMaxHold + const Duration(seconds: 1));
        await tester.pump();
        expect(backend.moveAxisCalls.last.axis, 0);
        expect(backend.moveAxisCalls.last.rate, 0.0);
        expect(backend.moveAxisCalls.last.rateIndex, isNull);
        await held.up();
        await tester.pump(const Duration(milliseconds: 50));
      });
    }
  });

  testWidgets('a driver that reports no rates says the steps are standard',
      (tester) async {
    await _pump(tester, const MountCapabilities(canMoveAxis: true));
    expect(find.text('Rates not reported by the driver: standard steps'),
        findsOneWidget);
  });

  testWidgets('reported rates carry no standard-steps caption', (tester) async {
    await _pump(tester, slewCapable);
    expect(find.textContaining('standard steps'), findsNothing);
    // The closed dropdown shows the rate and its speed.
    expect(find.text('4×  ·  0.017°/s', findRichText: true), findsOneWidget);
  });

  group('rate list', () {
    test('a 0 to 4 °/s range offers the steps inside it and its Max', () {
      final list = mountJogRates(const [MountMoveRate(minDegS: 0, maxDegS: 4)]);
      final shown = [for (final r in list.rates) '$r'];
      expect(list.reported, isTrue);
      expect(shown, [
        '0.5× · 0.002°/s',
        '1× · 0.004°/s',
        '2× · 0.008°/s',
        '4× · 0.017°/s',
        '8× · 0.033°/s',
        '16× · 0.067°/s',
        '32× · 0.134°/s',
        '64× · 0.267°/s',
        '128× · 0.535°/s',
        '256× · 1.07°/s',
        '512× · 2.14°/s',
        '720× · 3.01°/s',
        'Max · 957× · 4.00°/s',
      ]);
      expect(defaultMountJogRate(list.rates).label, '4×');
    });

    test('no entry is ever faster than the fastest rate reported', () {
      for (final max in [0.001, 0.01, 0.5, 1.07, 4.0, 9.5]) {
        final rates =
            mountJogRates([MountMoveRate(minDegS: 0, maxDegS: max)]).rates;
        for (final rate in rates) {
          expect(rate.degPerSec, lessThanOrEqualTo(max), reason: '$rate');
        }
        expect(rates.last.degPerSec, max);
      }
    });

    test('steps follow the ranges the mount reports, not the gaps', () {
      final rates = mountJogRates(const [
        MountMoveRate(minDegS: 0, maxDegS: 0.01),
        MountMoveRate(minDegS: 0.5, maxDegS: 2),
      ]).rates;
      expect(rates.map((r) => r.label),
          ['0.5×', '1×', '2×', '128×', '256×', 'Max']);
      expect(defaultMountJogRate(rates).label, '2×');
    });

    test('fixed speeds the driver reports are offered as they are', () {
      final list = mountJogRates(const [
        MountMoveRate(minDegS: 0.0042, maxDegS: 0.0042),
        MountMoveRate(minDegS: 0.067, maxDegS: 0.067),
        MountMoveRate(minDegS: 2, maxDegS: 2),
      ]);
      expect([
        for (final r in list.rates) '$r'
      ], [
        '1× · 0.004°/s',
        '16× · 0.067°/s',
        'Max · 479× · 2.00°/s',
      ]);
      expect(defaultMountJogRate(list.rates).label, '1×');
      for (final rate in list.rates) {
        expect(rate.degPerSec, lessThanOrEqualTo(2), reason: '$rate');
      }
    });

    test('INDI standard names read as words', () {
      final rates = mountJogRates(const [
        MountMoveRate(label: 'SLEW_GUIDE', index: 0),
        MountMoveRate(label: 'SLEW_CENTERING', index: 1),
        MountMoveRate(label: '', index: 2),
      ]).rates;
      expect(rates.map((r) => r.label), ['Guide', 'Centering', 'Rate 3']);
      expect(defaultMountJogRate(rates).index, 1);
    });

    test('nothing reported falls back to standard steps, said so', () {
      final list = mountJogRates(const []);
      expect(list.reported, isFalse);
      expect(
          list.rates.map((r) => r.label), ['0.5×', '4×', '16×', '64×', '256×']);
    });

    test('the pulse fallback keeps to the pulse range the mount reports', () {
      expect(mountJogPulseMs(null), kMountJogPulseMs);
      expect(
          mountJogPulseMs(const MountCapabilities(maxPulseGuideMs: 200)), 200);
      expect(
          mountJogPulseMs(const MountCapabilities(minPulseGuideMs: 900)), 900);
    });

    test('unknown capabilities fail closed rather than guessing', () {
      expect(mountJogModeFor(null), MountJogMode.unavailable);
    });
  });
}

/// Opens the Move rate dropdown and picks [label].
Future<void> _pickRate(WidgetTester tester, String label) async {
  await tester.tap(find.byKey(mountJogRateKey));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.text(label).last);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}
