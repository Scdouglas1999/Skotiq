// The desktop connect flow: one tap pairs and restarts linked, the code path
// asks for full access, the linked panel offers the way back, and a banner on
// a rejected token offers pairing again instead of a token to paste.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/connection/link_mismatch_actions.dart';
import 'package:skotiq_app/screens/connection/link_rig_dialog.dart';
import 'package:skotiq_app/screens/connection/rig_pairing_text.dart';
import 'package:skotiq_app/screens/connection/linked_rig_panel.dart';
import 'package:skotiq_app/screens/connection/disconnected_backend_banner.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_remote_protocol/client.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

class _Relauncher implements AppRelauncher {
  final reasons = <String>[];
  @override
  Future<bool> relaunch({required String reason}) async {
    reasons.add(reason);
    return true;
  }
}

class _FakeLinkService extends RigLinkService {
  _FakeLinkService(LinkedRigStore store) : super(store: store);

  final calls = <String>[];
  RigPairingFailure? oneTapFailure;

  @override
  Future<RigPairing> pairOneTap(
    DiscoveredServer host, {
    required String deviceName,
    bool fullAccess = false,
  }) async {
    calls.add('oneTap:${host.host}:$deviceName');
    if (oneTapFailure != null) throw oneTapFailure!;
    return const RigPairing(token: 'tok', scope: 'control');
  }

  @override
  Future<RigPairing> pairWithCode(
    DiscoveredServer host, {
    required String code,
    required String deviceName,
    required bool fullAccess,
  }) async {
    calls.add('code:$code:$fullAccess');
    return RigPairing(token: 'tok', scope: fullAccess ? 'admin' : 'control');
  }

  @override
  Future<RemotePairingStartResult> requestCode(DiscoveredServer host) async {
    calls.add('requestCode:${host.host}');
    return RemotePairingStartResult(
      expiresAt: DateTime(2026, 11, 11, 21, 5),
      expiresInSeconds: 300,
      delivery: const PairingCodeDelivery(
        operatorFile: true,
        operatorFileName: 'pairing-code.txt',
        console: false,
      ),
    );
  }
}

class _DisconnectedNotifier extends BackendNotifier {
  _DisconnectedNotifier(super.ref) {
    state = DisconnectedBackend();
  }
}

class _FixedStatus extends RemoteLaunchStatusNotifier {
  _FixedStatus(super.ref, RemoteLaunchStatus s) {
    state = s;
  }
  @override
  Future<bool> connect() async => false;
}

final _host = DiscoveredServer(
  host: '192.168.1.50',
  webPort: 8099,
  name: 'Skotiq',
  hostName: 'DESKTOP-OBS01',
  platform: 'windows',
  version: skotiqRelease,
  fingerprint:
      'dc2f261109b13423267823392fce64406b21767a95928a2e13eebef17fa85016',
  lanPairing: true,
);

final _headless = DiscoveredServer(
  host: '192.168.1.40',
  webPort: 8080,
  name: 'observatory-pi',
  hostName: 'observatory-pi',
  platform: 'linux',
  hostMode: SkotiqHostMode.headless,
  version: skotiqRelease,
  fingerprint:
      'ab12261109b13423267823392fce64406b21767a95928a2e13eebef17fa85016',
  lanPairing: true,
);

final _rig = LinkedRig(
  host: '192.168.1.50',
  port: 8099,
  name: 'DESKTOP-OBS01',
  tokenScope: 'control',
  pairedAt: DateTime.utc(2026, 11, 7),
);

void main() {
  late Directory dir;
  late LinkedRigStore store;
  late _FakeLinkService service;
  late _Relauncher relauncher;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('link_rig_flow');
    store = LinkedRigStore(
      dataDirectory: () async => dir,
      secureStore: InMemorySecureKeyValueStore(),
    );
    service = _FakeLinkService(store);
    relauncher = _Relauncher();
  });
  tearDown(() async {
    await store.settled;
    await dir.delete(recursive: true);
  });

  // Saving the pairing syncs the record to disk, which can take seconds on a
  // busy machine, so the wait is for the restart, not for a fixed time.
  Future<void> untilRelaunched(WidgetTester tester) async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (relauncher.reasons.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  }

  Widget app(Widget child, {List<Override> extra = const []}) => ProviderScope(
        overrides: [
          linkedRigStoreProvider.overrideWithValue(store),
          rigLinkServiceProvider.overrideWithValue(service),
          appRelauncherProvider.overrideWithValue(relauncher),
          ...extra,
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(body: child),
        ),
      );

  Future<void> setSize(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1400, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('one tap pairs, remembers the rig and restarts linked', (
    tester,
  ) async {
    await setSize(tester);
    await tester.pumpWidget(
      app(LinkRigDialog(request: LinkRigRequest.pair(_host))),
    );
    await tester.pump();

    expect(find.text('DESKTOP-OBS01'), findsOneWidget);
    expect(find.text('Windows · Skotiq $skotiqRelease · 192.168.1.50:8099'),
        findsOneWidget);
    expect(find.text('Identity dc2f 2611 09b1 3423'), findsOneWidget);
    // Nothing on the screen asks for a token.
    expect(find.textContaining('token'), findsNothing);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('link.oneTap')));
      await untilRelaunched(tester);
    });

    expect(service.calls.single, startsWith('oneTap:192.168.1.50:Skotiq on'));
    expect(relauncher.reasons, ['Linked to DESKTOP-OBS01']);
    final saved = await tester.runAsync(store.load);
    expect(saved!.active, isTrue);
    expect(saved.fingerprint, _host.fingerprint);
    expect(await tester.runAsync(store.readToken), 'tok');
  });

  testWidgets('a pairing that fails keeps this computer on its own rig', (
    tester,
  ) async {
    await setSize(tester);
    service.oneTapFailure = const RigPairingFailure(
      RigPairingFailureKind.unreachable,
      'DESKTOP-OBS01 did not answer.',
    );
    await tester.pumpWidget(
      app(LinkRigDialog(request: LinkRigRequest.pair(_host))),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('link.oneTap')));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    await tester.pump();

    expect(
      find.text("Can't reach DESKTOP-OBS01 at 192.168.1.50:8099."),
      findsOneWidget,
    );
    expect(relauncher.reasons, isEmpty, reason: 'nothing restarts linked');
    expect(await tester.runAsync(store.load), isNull);
    expect(await tester.runAsync(store.readToken), isNull);
    expect(find.byKey(const ValueKey('link.oneTap')), findsOneWidget,
        reason: 'the dialog stays open to try again');
  });

  testWidgets(
      'a host of another release says which side to update and '
      'offers no pairing', (tester) async {
    await setSize(tester);
    final older = _host.copyWith(version: '0.0.1');
    await tester.pumpWidget(
      app(LinkRigDialog(request: LinkRigRequest.pair(older))),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('link.versionMismatch')), findsOneWidget);
    expect(
      find.textContaining(
        'The host runs Skotiq 0.0.1 and this device runs Skotiq '
        '$skotiqRelease. Update the host to Skotiq $skotiqRelease, then '
        'connect again.',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('link.oneTap')), findsNothing);
    expect(find.byKey(const ValueKey('link.pairCode')), findsNothing);
  });

  testWidgets(
      'an older host is offered "Update the host", with the token '
      'this device holds for it', (tester) async {
    await setSize(tester);
    final older = _host.copyWith(version: '0.0.1', authToken: 'paired-token');
    final opened = <(DiscoveredServer, String)>[];
    await tester.pumpWidget(
      app(
        LinkRigDialog(request: LinkRigRequest.pair(older)),
        extra: [
          hostUpdateOpenerProvider.overrideWithValue(
            (context, host, token) async => opened.add((host, token)),
          ),
        ],
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('link.updateThisApp')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('link.updateHost')));
    await tester.pumpAndSettle();

    expect(opened, hasLength(1));
    expect(opened.single.$1.host, older.host);
    expect(opened.single.$2, 'paired-token');
  });

  testWidgets('an older host this device never paired with is updated there',
      (tester) async {
    await setSize(tester);
    await tester.pumpWidget(
      app(
        LinkRigDialog(
          request: LinkRigRequest.pair(
            _host.copyWith(version: '0.0.1', authRequired: true),
          ),
        ),
      ),
    );
    await tester.pump();

    // The remembered rig is read from disk, which needs real time.
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('link.updateHost')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();

    expect(
      find.textContaining('is not paired with DESKTOP-OBS01 yet'),
      findsOneWidget,
    );
  });

  testWidgets('a newer host is answered with "Update this app"', (
    tester,
  ) async {
    await setSize(tester);
    await tester.pumpWidget(
      app(
        LinkRigDialog(
          request: LinkRigRequest.pair(_host.copyWith(version: '99.0.0')),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('link.updateThisApp')), findsOneWidget);
    expect(find.byKey(const ValueKey('link.updateHost')), findsNothing);
  });

  testWidgets(
      'a remembered host that does not answer is unreachable, not a '
      'release mismatch', (tester) async {
    await setSize(tester);
    final remembered = LinkedRig(
      host: '192.168.1.50',
      port: 8099,
      name: 'DESKTOP-OBS01',
      version: '0.0.1',
      tokenScope: 'control',
      pairedAt: DateTime.utc(2026, 11, 7),
    );
    await tester.pumpWidget(
      app(
        LinkRigDialog(request: LinkRigRequest.repair(remembered)),
        extra: [
          rigInfoFetcherProvider.overrideWithValue(
            (host) async => ServerRead(
              host,
              const LinkProblem.unreachable('192.168.1.50:8099'),
            ),
          ),
        ],
      ),
    );
    // The remembered record is read from disk, which needs real time.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('link.versionMismatch')), findsNothing);
    expect(find.byKey(const ValueKey('link.updateHost')), findsNothing);
    expect(
      find.textContaining('No answer from 192.168.1.50:8099'),
      findsOneWidget,
    );
  });

  testWidgets('a host that wants a code says so, and the code asks for admin',
      (tester) async {
    await setSize(tester);
    service.oneTapFailure = const RigPairingFailure(
      RigPairingFailureKind.oneTapUnavailable,
      'code',
    );
    await tester.pumpWidget(
      app(LinkRigDialog(request: LinkRigRequest.pair(_host))),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('link.oneTap')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    await tester.pump();
    expect(
      find.text('DESKTOP-OBS01 asks for a pairing code. Type the code it '
          'shows below.'),
      findsOneWidget,
    );

    await tester.enterText(
        find.byKey(const ValueKey('link.code')), 'orbit nebula 4821');
    await tester.tap(find.byType(SkotiqCheckbox));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('link.pairCode')));
      await untilRelaunched(tester);
    });
    expect(service.calls.last, 'code:orbit nebula 4821:true');
    final saved = await tester.runAsync(store.load);
    expect(saved!.tokenScope, 'admin');
  });

  testWidgets(
      'a headless host that wants a code makes one on the tap and the dialog '
      'says where to read it', (tester) async {
    await setSize(tester);
    service.oneTapFailure = const RigPairingFailure(
      RigPairingFailureKind.oneTapUnavailable,
      'code',
    );
    await tester.pumpWidget(
      app(LinkRigDialog(request: LinkRigRequest.pair(_headless))),
    );
    await tester.pump();
    // A headless host has no Settings screen to send anyone to.
    expect(find.textContaining('Settings > Remote access'), findsNothing);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('link.oneTap')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    await tester.pump();

    expect(service.calls, [
      startsWith('oneTap:192.168.1.40'),
      'requestCode:192.168.1.40',
    ]);
    expect(find.byKey(const ValueKey('link.error')), findsNothing);
    final where = tester
        .widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('link.codeWhereabouts')),
            matching: find.byType(Text),
          ),
        )
        .data!;
    expect(where, contains('observatory-pi asks for a code'));
    expect(where, contains('valid until 21:05'));
    expect(where, contains('pairing-code.txt'));
    expect(find.text('Get a new code'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('link.code')),
      'ORBIT-NEBULA-4821',
    );
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('link.pairCode')));
      await untilRelaunched(tester);
    });
    expect(service.calls.last, startsWith('code:ORBIT-NEBULA-4821:'));
    expect(relauncher.reasons, ['Linked to observatory-pi']);
  });

  test('an address typed with its port is split', () {
    RigAddress typed(String host, [String port = '8080']) =>
        typedRigAddress(host, port);
    expect(typed(' 192.168.1.50:8099 ').authority, '192.168.1.50:8099');
    expect(typed(' 192.168.1.50:8099 ').portTyped, isTrue);
    expect(typed('observatory-pi', '8099').authority, 'observatory-pi:8099');
    expect(typed('observatory-pi').portTyped, isFalse);
    expect(typed('fe80::1').host, 'fe80::1');
    expect(typed('fe80::1').port, 8080);
    expect(typed('[fe80::1]:8099').host, 'fe80::1');
    expect(typed('[fe80::1]:8099').port, 8099);
    expect(() => typed('  '), throwsFormatException);
    expect(() => typed('observatory-pi', '70000'), throwsFormatException);
  });

  test('an address pasted as a URL is asked over its own scheme', () {
    final typed = typedRigAddress('https://rig.tail1234.ts.net', '8443');
    expect(typed.host, 'rig.tail1234.ts.net');
    expect(typed.port, 8443);
    expect(typed.scheme, 'https');
    expect(typed.schemeTyped, isTrue);
    final withPort = typedRigAddress('https://rig.tail1234.ts.net:9443/', '');
    expect(withPort.port, 9443);
    expect(withPort.scheme, 'https');
  });

  test('where a headless host put its code', () {
    RemotePairingStartResult made(PairingCodeDelivery? delivery) =>
        RemotePairingStartResult(
          expiresAt: DateTime(2026, 11, 11, 21, 5),
          expiresInSeconds: 300,
          delivery: delivery,
        );
    expect(
      describeCodeWhereabouts(
        'pi',
        made(
          const PairingCodeDelivery(
            operatorFile: true,
            operatorFileName: 'pairing-code.txt',
            console: true,
          ),
        ),
        askedForCode: false,
      ),
      'pi made a code, valid until 21:05. Read it on pi from the file '
      'pairing-code.txt in its Skotiq data folder (its console names that '
      'folder when Skotiq starts), or from its console.',
    );
    expect(
      describeCodeWhereabouts(
        'pi',
        made(
          const PairingCodeDelivery(
            operatorFile: false,
            operatorFileName: 'pairing-code.txt',
            console: false,
          ),
        ),
        askedForCode: false,
      ),
      contains('--pairing-print-codes'),
    );
  });

  testWidgets('asking for full access offers only the code', (tester) async {
    await setSize(tester);
    await tester.pumpWidget(
      app(
        LinkRigDialog(
          request: LinkRigRequest.pair(_host, fullAccess: true),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Link with admin access'), findsOneWidget);
    expect(find.byKey(const ValueKey('link.oneTap')), findsNothing);
    expect(find.byKey(const ValueKey('link.code')), findsOneWidget);
  });

  testWidgets('a desktop that owns its rig is offered Connect', (tester) async {
    await setSize(tester);
    await tester.pumpWidget(app(const LinkedRigPanel()));
    await tester.pump();
    expect(find.text('Connect to an imaging computer'), findsOneWidget);
    expect(find.byKey(const ValueKey('linkRig.connect')), findsOneWidget);
  });

  testWidgets('a pairing kept after "use this computer" can be linked again',
      (tester) async {
    await setSize(tester);
    await tester.runAsync(() async {
      await store.save(_rig, token: 't');
      await store.setActive(false);
    });
    await tester.pumpWidget(app(const LinkedRigPanel()));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pump();
    expect(find.text('Linked before: DESKTOP-OBS01'), findsOneWidget);
    expect(find.text('Link again'), findsOneWidget);
  });

  testWidgets('a linked desktop shows its rig, access and the way back', (
    tester,
  ) async {
    await setSize(tester);
    await tester.pumpWidget(
      app(
        const LinkedRigPanel(),
        extra: [
          remoteLaunchTargetProvider.overrideWithValue(
            const RemoteLaunchTarget(
              host: '192.168.1.50',
              port: 8099,
              name: 'DESKTOP-OBS01',
              remembered: true,
            ),
          ),
          launchLinkedRigProvider.overrideWithValue(_rig),
        ],
      ),
    );
    await tester.pump();
    expect(find.textContaining('Linked to DESKTOP-OBS01'), findsOneWidget);
    expect(find.byKey(const ValueKey('linkRig.fullAccess')), findsOneWidget);
    expect(find.text('Pair again'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('linkRig.useThisComputer')));
    await tester.pumpAndSettle();
    expect(find.text('Use this computer instead?'), findsOneWidget);
  });

  testWidgets('a rejected token offers pairing again, never a token to paste',
      (tester) async {
    await setSize(tester);
    await tester.pumpWidget(
      app(
        const DisconnectedBackendBanner(),
        extra: [
          backendProvider.overrideWith(_DisconnectedNotifier.new),
          remoteLaunchTargetProvider.overrideWithValue(
            const RemoteLaunchTarget(
              host: '192.168.1.50',
              port: 8099,
              name: 'DESKTOP-OBS01',
              remembered: true,
            ),
          ),
          launchLinkedRigProvider.overrideWithValue(_rig),
          remoteLaunchStatusProvider.overrideWith(
            (ref) => _FixedStatus(
              ref,
              const RemoteLaunchStatus.failed(
                RemoteLaunchFailure.tokenRejected,
                '401',
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pump();
    expect(
        find.byKey(const ValueKey('remoteBanner.pairAgain')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('remoteBanner.useThisComputer')),
      findsOneWidget,
    );
    expect(find.textContaining('Copy the token'), findsNothing);
  });

  test('host descriptions and fingerprints read the way the host shows them',
      () {
    expect(
      describeDiscoveredHost(
        DiscoveredServer(
          host: '10.0.0.2',
          webPort: 8080,
          name: 'pi',
          platform: 'linux',
          hostMode: SkotiqHostMode.headless,
        ),
      ),
      'Linux · headless · 10.0.0.2:8080',
    );
    expect(formatFingerprint('ABCDEF0123456789ffff'), 'abcd ef01 2345 6789');
  });
}
