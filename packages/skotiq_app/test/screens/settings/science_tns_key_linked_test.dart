// On a linked client the Science page's TNS bot key row keeps the key where
// the imaging host's TNS queries and submissions read it: the host's keyring,
// through its write-only route. This machine's keyring is never written.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/science_settings.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

class _Science extends ScienceSettingsNotifier {
  @override
  Future<ScienceSettings> build() async => const ScienceSettings();
}

/// The imaging host's transient routes: the key it was sent, and whether its
/// keyring holds one.
class _Host extends Mock implements NetworkBackend, HostTransients {
  _Host() {
    RemoteHost.attach(this, domains: [this]);
  }

  final stored = <String>[];
  bool refuse = false;

  @override
  Future<bool> tnsApiKeyStored() async => stored.isNotEmpty;

  @override
  Future<void> storeTnsApiKey(String apiKey) async {
    if (refuse) throw StateError('the host keyring is locked');
    stored.add(apiKey);
  }
}

class _LinkedBackendNotifier extends BackendNotifier {
  _LinkedBackendNotifier(super.ref, SkotiqBackend backend) {
    // ignore: invalid_use_of_protected_member
    state = backend;
  }
}

Finder _keyField() => find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          (w.decoration?.hintText == 'paste key' ||
              w.decoration?.hintText == '•••••• (stored securely)'),
      description: 'the TNS bot key field',
    );

Future<({_Host host, SecretsStore thisKeyring})> _pumpLinked(
  WidgetTester tester, {
  bool admin = true,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(1400, 2400);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final host = _Host();
  when(() => host.eventStream).thenAnswer((_) => const Stream.empty());
  final thisKeyring = SecretsStore(InMemorySecureKeyValueStore());
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        backendProvider.overrideWith(
          (ref) => _LinkedBackendNotifier(ref, host),
        ),
        hostAdminAccessProvider.overrideWith((ref) async => admin),
        scienceSettingsProvider.overrideWith(_Science.new),
        scienceRawSettingsProvider
            .overrideWith((ref) async => <String, String>{}),
        skyAtlasStorageBytesProvider.overrideWith((ref) async => null),
        secretsStoreProvider.overrideWithValue(thisKeyring),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: const Scaffold(body: ScienceSettingsPage()),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return (host: host, thisKeyring: thisKeyring);
}

Future<void> _typeAndBlur(WidgetTester tester, String text) async {
  await tester.ensureVisible(_keyField());
  await tester.enterText(_keyField(), text);
  await tester.pump();
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  testWidgets('a linked client stores the TNS key on the imaging computer',
      (tester) async {
    final linked = await _pumpLinked(tester);

    await _typeAndBlur(tester, 'fake-test-key');

    expect(linked.host.stored, ['fake-test-key']);
    expect(
      await linked.thisKeyring.has(SecretField.tnsApiKey),
      isFalse,
      reason: "the host never reads this machine's keyring",
    );
    expect(
      find.textContaining(
        "Stored securely in the imaging computer's keyring. Enter a new value",
      ),
      findsOneWidget,
    );
  });

  testWidgets('a key the host could not store is reported, not cleared',
      (tester) async {
    final linked = await _pumpLinked(tester);
    linked.host.refuse = true;

    await _typeAndBlur(tester, 'fake-test-key');

    expect(
      find.textContaining('Could not store the TNS bot key on the imaging '
          'computer'),
      findsWidgets,
    );
    expect(await linked.thisKeyring.has(SecretField.tnsApiKey), isFalse);
  });

  testWidgets('a link without admin access says where the key is set',
      (tester) async {
    await _pumpLinked(tester, admin: false);

    expect(_keyField(), findsNothing);
    expect(
      find.textContaining('Not set. Set it on the imaging computer'),
      findsOneWidget,
    );
  });
}
