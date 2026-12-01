part of '../profile_service.dart';

extension _ProfileServiceBackends on ProfileService {
  void _requireAuthority(_BackendAuthority authority) =>
      authority.ensureCurrent('the profile operation was running');

  Future<EquipmentProfileModel?> _getProfileModelById(
    int profileId, {
    _BackendAuthority? authority,
  }) async {
    final operation = authority ?? _authority;
    final profile = await _store.profileById(profileId);
    _requireAuthority(operation);
    return profile;
  }

  Future<EquipmentProfileModel?> _getStartupProfileModel({
    _BackendAuthority? authority,
  }) async {
    final operation = authority ?? _authority;
    final profile = await _store.startupProfile();
    _requireAuthority(operation);
    return profile;
  }

  /// Save [profile] through the profile store, the one writer of a profile.
  Future<void> _persistProfileModel(
    EquipmentProfileModel profile, {
    _BackendAuthority? authority,
  }) async {
    final operation = authority ?? _authority;
    _requireAuthority(operation);
    await _profiles().saveProfile(profile);
    _requireAuthority(operation);
  }

  /// Connect devices from a profile model (local FFI or remote host).
  ///
  /// Reuses the canonical [DeviceService.connectAllFromProfile] progress path:
  /// every configured device is dispatched (in parallel) and reports its own
  /// outcome, so one offline device cannot abort the sweep and strand the rest.
  /// Per-device failures are aggregated and, if any occurred, surfaced as a
  /// [ProfileAutoConnectException] rather than read as a clean connect-all.
  Future<void> _connectProfileDevicesFromModel(
    EquipmentProfileModel profile, {
    String progressSource = 'Profile connect',
  }) async {
    final sweep = await _deviceService().connectProfile(
      profile,
      source: progressSource,
    );
    final failures = [
      for (final failure in sweep.failures)
        (
          device: _deviceCalled(profile, failure.deviceType),
          deviceId: failure.deviceId,
          reason: '${failure.errorMessage ?? failure.error ?? 'unknown error'}',
        ),
    ];

    if (failures.isNotEmpty) {
      throw ProfileAutoConnectException(
        profileName: profile.name,
        failures: failures,
      );
    }
  }

  /// What a person calls the device a sweep names by [label] ("focuser",
  /// "guide camera"): its kind, and the name the profile gives it.
  String _deviceCalled(EquipmentProfileModel profile, String label) {
    final (String kind, String? name) = label == guideCameraLabel
        ? ('Guide camera', profile.guideCameraName)
        : switch (DeviceType.values.where((type) => type.noun == label)) {
            final types when types.isNotEmpty => (
              types.first.displayName,
              profile.deviceNameFor(types.first),
            ),
            _ => (label, null),
          };
    final trimmed = name?.trim() ?? '';
    return trimmed.isEmpty ? kind : '$kind ($trimmed)';
  }

  Future<int> _createProfileFromExport(
    ProfileExportData data, {
    required _BackendAuthority authority,
  }) async {
    _requireAuthority(authority);
    final takenNames = [for (final p in await _store.allProfiles()) p.name];
    _requireAuthority(authority);
    var name = data.name;
    var suffix = 1;
    while (takenNames.contains(name)) {
      name = '${data.name} ($suffix)';
      suffix++;
    }
    final id = await _store.addProfile(data.toModel(name: name));
    _requireAuthority(authority);
    return id;
  }
}

/// The equipment profiles the profile operations read, and where an imported
/// profile is added: this process's database, or the linked host's.
abstract interface class ProfileStore {
  Future<List<EquipmentProfileModel>> allProfiles();

  Future<EquipmentProfileModel?> profileById(int profileId);

  /// The default profile, else the active one.
  Future<EquipmentProfileModel?> startupProfile();

  /// Adds [profile] as a new profile and returns its id.
  Future<int> addProfile(EquipmentProfileModel profile);
}

/// [ProfileStore] in this process's database.
class LocalProfileStore implements ProfileStore {
  LocalProfileStore(this._dao);

  final EquipmentProfilesDao _dao;

  @override
  Future<List<EquipmentProfileModel>> allProfiles() async => [
    for (final row in await _dao.getAllProfiles()) row.toModel(),
  ];

  @override
  Future<EquipmentProfileModel?> profileById(int profileId) async =>
      (await _dao.getProfileById(profileId))?.toModel();

  @override
  Future<EquipmentProfileModel?> startupProfile() async =>
      (await _dao.getDefaultProfile() ?? await _dao.getActiveProfile())
          ?.toModel();

  @override
  Future<int> addProfile(EquipmentProfileModel profile) => _dao.createProfile(
    profile.toCompanion().copyWith(updatedAt: const Value.absent()),
  );
}

/// [ProfileStore] of a linked host. [onProfilesAdded] runs after a profile
/// is added there, so the profile list re-reads.
class HostProfileStore implements ProfileStore {
  HostProfileStore(this._host, {required void Function() onProfilesAdded})
    : _onProfilesAdded = onProfilesAdded;

  final HostProfiles _host;
  final void Function() _onProfilesAdded;

  @override
  Future<List<EquipmentProfileModel>> allProfiles() async => [
    for (final profile in await _host.getProfiles())
      equipmentProfileFromRemote(profile),
  ];

  @override
  Future<EquipmentProfileModel?> profileById(int profileId) async {
    for (final profile in await _host.getProfiles()) {
      if (int.tryParse(profile.id) == profileId) {
        return equipmentProfileFromRemote(profile);
      }
    }
    return null;
  }

  @override
  Future<EquipmentProfileModel?> startupProfile() async {
    remote_profile.EquipmentProfile? defaultProfile;
    remote_profile.EquipmentProfile? activeProfile;
    for (final profile in await _host.getProfiles()) {
      if (profile.isDefault) defaultProfile = profile;
      if (profile.isActive) activeProfile = profile;
    }
    final chosen = defaultProfile ?? activeProfile;
    return chosen == null ? null : equipmentProfileFromRemote(chosen);
  }

  @override
  Future<int> addProfile(EquipmentProfileModel profile) async {
    final id = await _host.saveProfile(profile.toRemoteProfile());
    _onProfilesAdded();
    return id;
  }
}
