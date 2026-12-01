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
/// hydrates the provider from the setting; a preset added before that read
/// finishes is kept after the saved ones. After that every change to the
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

  Future<void> hydrate() async {
    try {
      final stored = await _storedPresets(dao);
      if (disposed) return;
      if (stored != null && stored.isNotEmpty) {
        final merged = _withEarlyEdits(
          FovPresetsState.fromJsonString(stored),
          ref.read(fovPresetsProvider),
        ).toJsonString();
        ref.read(fovPresetsProvider.notifier).hydrate(merged);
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
    if (!disposed) await persist(ref.read(fovPresetsProvider));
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

/// [saved] with the presets [early] holds that [saved] does not, after the
/// saved ones. Before hydration the collection starts empty, so those are
/// presets the operator added meanwhile; the one made active then stays
/// active.
FovPresetsState _withEarlyEdits(FovPresetsState saved, FovPresetsState early) {
  final savedIds = {for (final preset in saved.presets) preset.id};
  final added = [
    for (final preset in early.presets)
      if (!savedIds.contains(preset.id)) preset,
  ];
  if (added.isEmpty) return saved;
  return FovPresetsState(
    presets: [...saved.presets, ...added],
    activeId: early.activeId ?? saved.activeId,
  );
}
