import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/profile_service.dart';
import 'async_scope.dart';
import 'database_provider.dart';
import 'device_service_providers.dart';
import 'host_role.dart';
import 'profiles_provider.dart';
import 'settings_provider.dart';

/// The equipment profiles of whichever machine is the imaging host, as the
/// profile operations read them.
final profileStoreProvider = hostRoleProvider<ProfileStore>(
  here: (ref) => LocalProfileStore(ref.watch(equipmentProfilesDaoProvider)),
  linked: (ref, host) => HostProfileStore(
    host.profiles,
    onProfilesAdded: () => ref.invalidate(equipmentProfilesProvider),
  ),
);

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
