import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart' show StoreSettings;
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_planetarium/skotiq_planetarium.dart';

/// SharedPreferences key the presets were kept under before they moved to
/// [StoreSettings.planetariumFovPresets]. Read once, when the setting has no
/// row, and removed once carried.
const String fovPresetsPreferencesKey = 'planetarium.fovPresets';

/// Keeps the planetarium's [fovPresetsProvider] in
/// [StoreSettings.planetariumFovPresets].
///
/// The planetarium package has no storage of its own. On first read this
/// hydrates the provider from the setting; after that every change to the
/// preset collection is written back, deferred to a microtask so a burst of
/// edits (a drag) is one write.
///
/// Watch this provider once high in the planetarium screen tree to activate it.
final fovPresetsSyncProvider = Provider<void>((ref) {
  final dao = ref.watch(settingsDaoProvider);
  var hydrated = false;
  var disposed = false;
  String? lastWritten;
  ref.onDispose(() => disposed = true);

  Future<void> hydrate() async {
    try {
      final stored = await _storedPresets(dao);
      if (disposed) return;
      if (stored != null && stored.isNotEmpty) {
        ref.read(fovPresetsProvider.notifier).hydrate(stored);
        lastWritten = stored;
      }
    } catch (e, st) {
      Log.warning(
        'Failed to hydrate FOV presets: $e',
        source: 'FovPresetsSync',
        error: e,
        stackTrace: st,
      );
    } finally {
      if (!disposed) hydrated = true;
    }
  }

  Future<void> persist(FovPresetsState state) async {
    // Don't overwrite storage with the empty default before hydration has had
    // a chance to load the user's saved presets.
    if (!hydrated || disposed) return;
    final json = state.toJsonString();
    if (json == lastWritten) return;
    lastWritten = json;
    try {
      await dao.write(StoreSettings.planetariumFovPresets, json);
    } catch (e, st) {
      Log.warning(
        'Failed to persist FOV presets: $e',
        source: 'FovPresetsSync',
        error: e,
        stackTrace: st,
      );
    }
  }

  ref.listen<FovPresetsState>(fovPresetsProvider, (previous, next) {
    // Defer to a microtask to avoid touching providers during build and to
    // coalesce same-frame bursts.
    Future.microtask(() => persist(next));
  });

  Future.microtask(hydrate);
});

/// The stored presets document, carrying it from SharedPreferences into the
/// setting first when the setting has no row yet.
Future<String?> _storedPresets(SettingsDao dao) async {
  const setting = StoreSettings.planetariumFovPresets;
  final row = (await dao.readRows([setting]))[setting.key];
  if (row != null) return row;
  final preferences = await SharedPreferences.getInstance();
  final carried = preferences.getString(fovPresetsPreferencesKey);
  if (carried == null || carried.isEmpty) return null;
  await dao.write(setting, carried);
  await preferences.remove(fovPresetsPreferencesKey);
  return carried;
}
