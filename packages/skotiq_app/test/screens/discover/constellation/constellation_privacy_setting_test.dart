import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/discover/constellation/constellation_ui_providers.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';

import '../../../harness/mock_database.dart' show inMemoryDatabaseOverride;

void main() {
  Future<ConstellationPrivacy> privacyStored(String? stored) async {
    final container =
        ProviderContainer(overrides: [inMemoryDatabaseOverride()]);
    addTearDown(container.dispose);
    if (stored != null) {
      await container
          .read(settingsDaoProvider)
          .setSetting(StoreSettings.constellationPrivacy.key, stored);
    }
    return container.read(constellationPrivacyProvider.future);
  }

  test('a stored privacy choice reads back', () async {
    expect(await privacyStored('subs'), ConstellationPrivacy.subs);
    expect(await privacyStored('sums'), ConstellationPrivacy.sums);
  });

  test('no choice, or a value this build does not know, reads as sums',
      () async {
    expect(await privacyStored(null), ConstellationPrivacy.sums);
    expect(await privacyStored('everything'), ConstellationPrivacy.sums);
  });
}
