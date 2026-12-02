part of '../network_backend.dart';

/// The equipment profiles of a linked imaging host, as its client reads and
/// changes them.
///
/// The remote half of a feature whose local half is the profiles DAO and
/// `ProfileService` in this process; reached through `backend.remoteHost`,
/// which is null locally.
class HostProfiles extends _HostDomain {
  HostProfiles(super.link);
  Future<List<EquipmentProfileModel>> getProfiles() => _link.getProfiles();

  Future<EquipmentProfileModel?> getActiveProfile() => _link.getActiveProfile();

  /// Save [profile] on the host and return the id of the row it saved.
  Future<int> saveProfile(EquipmentProfileModel profile) =>
      _link.saveProfile(profile);

  Future<void> deleteProfile(String profileId) =>
      _link.deleteProfile(profileId);

  /// Makes [profileId] the host's active profile.
  Future<void> loadProfile(String profileId) => _link.loadProfile(profileId);

  Future<int> saveProfileFields(
    EquipmentProfileModel profile, {
    required Set<String>? fields,
  }) => _link.saveProfileFields(profile, fields: fields);

  /// Set [profileId] as the host's default startup profile (atomically
  /// unsetting the previous default and making this row active). Routes to the
  /// dedicated host endpoint because the generic saveProfile path preserves the
  /// host row's existing `isDefault` and cannot flip the default.
  ///
  /// NetworkBackend-only (not on the abstract ProfileSettingsBackend role) so
  /// FfiBackend/DisconnectedBackend need no implementation.
  Future<void> setDefaultProfileRemote(String profileId) async {
    await _post(ProfileApi.setDefaultProfile, path: {'profileId': profileId});
  }

  /// Clear the host's default startup profile (unset `isDefault` on every
  /// row). Routes to the dedicated host endpoint because saveProfile preserves
  /// the host row's existing `isDefault`. NetworkBackend-only.
  Future<void> clearDefaultProfileRemote() async {
    await _post(ProfileApi.clearDefaultProfile);
  }

  /// Persist [orderedIds] as the host's profile display order. Routes to the
  /// dedicated host endpoint because saveProfile preserves the host row's
  /// existing `sortOrder`. NetworkBackend-only.
  Future<void> reorderProfilesRemote(List<int> orderedIds) async {
    await _post(
      ProfileApi.reorderProfiles,
      body: ProfileReorderRequest(orderedIds).toJson(),
    );
  }
}
