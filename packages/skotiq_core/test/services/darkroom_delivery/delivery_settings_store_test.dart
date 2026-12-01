// The keyring entry an SFTP destination's key is stored under. The row's
// `secret_ref` names it and `SftpTransport` reads it verbatim, so its format is
// persisted data: keys stored by an earlier release must still be found.

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

void main() {
  late SkotiqDatabase db;
  late InMemorySecureKeyValueStore keyring;
  late DaoDeliverySettingsStore store;

  setUp(() {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    keyring = InMemorySecureKeyValueStore();
    store = DaoDeliverySettingsStore(
      targets: db.deliveryTargetsDao,
      journal: db.deliveryJournalDao,
      secrets: SecretsStore(keyring),
      folderExists: (_) async => true,
    );
  });

  tearDown(() => db.close());

  test('a destination key is stored under its row id', () async {
    expect(deliverySecretRef(7), 'delivery.target.7.private_key');

    final id = await store.createDestination(
      name: 'Observatory NAS',
      kind: ArtifactDestinationKind.sftp,
      configJson: '{}',
      content: const {ArtifactContent.linearMasters},
      enabled: true,
    );
    await store.storeSecret(id, 'KEY MATERIAL');

    final row = await db.deliveryTargetsDao.getById(id);
    expect(row?.secretRef, 'delivery.target.$id.private_key');
    expect(
      await SecretsStore(keyring).read('delivery.target.$id.private_key'),
      'KEY MATERIAL',
    );

    final listed = await store.listDestinations();
    expect(listed.views.single.secret, StoredSecretState.present);

    await store.clearSecret(id);
    expect((await db.deliveryTargetsDao.getById(id))?.secretRef, isNull);
    expect(
      (await store.listDestinations()).views.single.secret,
      StoredSecretState.absent,
    );
  });
}
