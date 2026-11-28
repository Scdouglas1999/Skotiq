/// The host follows a routing matrix a linked client wrote into its settings
/// store, and an edit made on the host while it reloads is still saved.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

void main() {
  late SkotiqDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        secretsStoreProvider.overrideWithValue(
          SecretsStore(InMemorySecureKeyValueStore()),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  const telegramOnly = NotificationRoutingRule(
    transports: [NotificationTransportKind.telegram],
  );

  /// What the host's settings-store route does for a client's write.
  Future<void> clientWrites(NotificationRoutingMatrix matrix) async {
    await db.settingsDao.setSetting(
      'notification_routing_matrix',
      jsonEncode(matrix.toJson()),
    );
    container.read(settingsStoreRevisionProvider.notifier).state++;
    container.read(settingsRowChangesProvider).announce({
      'notification_routing_matrix',
    });
  }

  test('a matrix written to the store is the one the host uses', () async {
    final seen = <NotificationRoutingMatrix>[];
    container.listen(notificationRoutingMatrixProvider, (_, next) {
      if (next case AsyncData(:final value)) seen.add(value);
    }, fireImmediately: true);
    final before = await container.read(
      notificationRoutingMatrixProvider.future,
    );
    expect(
      before.ruleFor(NotificationCategory.sequenceFailed),
      isNot(telegramOnly),
    );

    await clientWrites(
      before.withRule(NotificationCategory.sequenceFailed, telegramOnly),
    );
    await pumpEventQueue();

    expect(
      seen.last.ruleFor(NotificationCategory.sequenceFailed),
      telegramOnly,
    );
  });

  test('a host edit made while the matrix reloads is saved', () async {
    container.listen(notificationRoutingMatrixProvider, (_, _) {});
    final before = await container.read(
      notificationRoutingMatrixProvider.future,
    );
    await clientWrites(
      before.withRule(NotificationCategory.sequenceFailed, telegramOnly),
    );

    await container
        .read(notificationRoutingMatrixProvider.notifier)
        .setEnabled(false);
    await pumpEventQueue();

    final stored = NotificationRoutingMatrix.fromJson(
      jsonDecode(
            (await db.settingsDao.getSetting('notification_routing_matrix'))!,
          )
          as Map<String, dynamic>,
    );
    expect(stored.enabled, isFalse);
    final shown = container.read(notificationRoutingMatrixProvider).value!;
    expect(shown.enabled, isFalse);
  });
}
