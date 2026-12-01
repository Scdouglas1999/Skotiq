// On a linked client the transport configs are the host's, read over its
// routes, with a set secret as the set marker; a host announcement that they
// changed reads them again.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import '../harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _Backend extends BackendNotifier {
  _Backend(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

HostTransportConfig _email(String smtpHost) => HostTransportConfig(
  config: EmailTransportConfig(smtpHost: smtpHost).toJson(),
  secretsSet: {SecretField.emailPassword},
);

void main() {
  test('the host configs are read, and read again when the host says they '
      'changed', () async {
    final events = StreamController<SkotiqEvent>.broadcast();
    addTearDown(events.close);
    final remote = _MockNetworkBackend();
    when(() => remote.eventStream).thenAnswer((_) => events.stream);
    var host = 'smtp.example.com';
    var reads = 0;
    when(
      () => remote.host.notifications.getNotificationTransports(),
    ).thenAnswer((_) async {
      reads++;
      return {NotificationTransportKind.email: _email(host)};
    });
    final phoneKeyring = SecretsStore(InMemorySecureKeyValueStore());
    final container = ProviderContainer(
      overrides: [
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        backendProvider.overrideWith((ref) => _Backend(ref, remote)),
        secretsStoreProvider.overrideWithValue(phoneKeyring),
      ],
    );
    addTearDown(container.dispose);
    container.listen(emailTransportConfigProvider, (_, _) {});

    final first = await container.read(emailTransportConfigProvider.future);
    expect(first.smtpHost, 'smtp.example.com');
    expect(first.password, credentialSetMarker);
    expect(reads, 1);

    host = 'smtp2.example.com';
    events.add(
      SkotiqEvent(
        timestamp: 0,
        severity: EventSeverity.info,
        category: EventCategory.system,
        eventType: hostStateChangedEventType,
        data: const {
          'entityType': HostMutationEntity.settings,
          'namespace': notificationTransportsNamespace,
        },
      ),
    );
    await pumpEventQueue();

    final second = await container.read(emailTransportConfigProvider.future);
    expect(second.smtpHost, 'smtp2.example.com');
    expect(reads, 2);
    expect(await phoneKeyring.read(SecretField.emailPassword), '');
  });
}
