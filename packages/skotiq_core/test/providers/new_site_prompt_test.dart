import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/services/site_change/new_site.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;
  late SkotiqDatabase database;

  setUp(() async {
    database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        newSitePromptProvider.overrideWith(
          (ref) => NewSitePromptNotifier(ref, settleTime: Duration.zero),
        ),
      ],
    );
    await container.read(appSettingsProvider.future);
    await container
        .read(appSettingsProvider.notifier)
        .updateLocation(latitude: 40.0, longitude: -75.0, elevation: 100);
  });

  tearDown(() async {
    container.dispose();
    await database.close();
  });

  Future<void> moveSiteTo(double latitude) async {
    await container
        .read(appSettingsProvider.notifier)
        .updateLocation(latitude: latitude, longitude: -75.0);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await pumpEventQueue();
  }

  test('off by default: moving the site asks nothing', () async {
    container.listen(newSitePromptProvider, (_, _) {});
    await moveSiteTo(41.0);
    expect(container.read(newSitePromptProvider), isNull);
  });

  test('a site moved further than the distance set asks once, and marking '
      'it new makes the calibration made before it stale', () async {
    await container
        .read(appSettingsProvider.notifier)
        .set(AppSettingDefs.newSitePromptKm, 5.0);
    container.listen(newSitePromptProvider, (_, _) {});
    await pumpEventQueue();

    await moveSiteTo(40.02);
    expect(container.read(newSitePromptProvider), isNull);

    await moveSiteTo(41.0);
    final asked = container.read(newSitePromptProvider)!;
    expect(asked.source, NewSiteSource.thisComputer);
    expect(asked.storedIsCandidate, isTrue);
    expect(asked.distanceKm, closeTo(109, 1));

    await container
        .read(newSitePromptProvider.notifier)
        .answer(asked, const NewSiteChoices(markAlignmentStale: true));
    expect(container.read(newSitePromptProvider), isNull);
    expect(container.read(siteMarkedNewAtProvider), isNotNull);

    // The same place again is not asked about.
    await moveSiteTo(40.0);
    container.read(newSitePromptProvider.notifier).state = null;
    await moveSiteTo(41.0);
    expect(container.read(newSitePromptProvider), isNull);
  });

  test(
    'a place asked about is not asked about again after a restart',
    () async {
      await container
          .read(appSettingsProvider.notifier)
          .set(AppSettingDefs.newSitePromptKm, 5.0);
      container.listen(newSitePromptProvider, (_, _) {});
      await pumpEventQueue();
      await moveSiteTo(41.0);
      final first = container.read(newSitePromptProvider)!;
      await container.read(newSitePromptProvider.notifier).dismiss(first);
      await moveSiteTo(40.0);
      final second = container.read(newSitePromptProvider)!;
      await container.read(newSitePromptProvider.notifier).dismiss(second);

      // A new process on the same database.
      container.dispose();
      container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          newSitePromptProvider.overrideWith(
            (ref) => NewSitePromptNotifier(ref, settleTime: Duration.zero),
          ),
        ],
      );
      await container.read(appSettingsProvider.future);
      container.listen(newSitePromptProvider, (_, _) {});
      await pumpEventQueue();
      await moveSiteTo(41.0);
      expect(container.read(newSitePromptProvider), isNull);
    },
  );

  test('a latitude and then a longitude typed in are one move', () async {
    container.dispose();
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        newSitePromptProvider.overrideWith(
          (ref) => NewSitePromptNotifier(
            ref,
            settleTime: const Duration(milliseconds: 200),
          ),
        ),
      ],
    );
    await container.read(appSettingsProvider.future);
    await container
        .read(appSettingsProvider.notifier)
        .set(AppSettingDefs.newSitePromptKm, 5.0);
    container.listen(newSitePromptProvider, (_, _) {});
    final settings = container.read(appSettingsProvider.notifier);
    await settings.updateLocation(latitude: 41.0, longitude: -75.0);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await settings.updateLocation(latitude: 41.0, longitude: -76.0);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(container.read(newSitePromptProvider), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final asked = container.read(newSitePromptProvider)!;
    expect(asked.key, '41.00,-76.00');
    // Measured from the site before the first edit, not the one between.
    expect(asked.distanceKm, closeTo(140, 2));
  });
}
