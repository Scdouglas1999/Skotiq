import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/profile_service.dart';
import 'async_scope.dart';
import 'database_provider.dart';
import 'device_service_providers.dart';
import 'linked_host.dart';
import 'profiles_provider.dart';
import 'settings_provider.dart';

/// The profiles the profile operations read: the linked host's, else this
/// process's database.
final profileStoreProvider = Provider<ProfileStore>((ref) {
  final host = ref.watch(linkedHostProfilesProvider);
  if (host == null) {
    return LocalProfileStore(ref.watch(equipmentProfilesDaoProvider));
  }
  return HostProfileStore(
    host,
    onProfilesAdded: () => ref.invalidate(equipmentProfilesProvider),
  );
});

final profileServiceProvider = Provider<ProfileService>(
  (ref) => profileServiceFor(ref, ref.watch(profileStoreProvider)),
);

/// A [ProfileService] over [store] that reads its other collaborators
/// through [ref]. Each operation is scoped to the backend through the
/// container, not [ref], so a continuation that outlives a backend swap never
/// touches [ref].
ProfileService profileServiceFor(Ref ref, ProfileStore store) => ProfileService(
  store: store,
  beginAuthority: () => ref.container.backendScopes().begin(),
  profiles: () => ref.read(equipmentProfilesProvider.notifier),
  autoConnectOnStartup: () => ref.read(autoConnectSettingsProvider.future),
  deviceService: () => ref.read(deviceServiceProvider),
);
