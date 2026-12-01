part of '../device_service.dart';

extension _DeviceServiceControlHelpers on DeviceService {
  /// connect and apply them to the active equipment profile ONLY when the
  /// profile has no explicit value set.
  ///
  /// Contract:
  /// - Query the camera SDK via [SkotiqBackend.cameraGetRecommendedSettings].
  /// - If unityGain is non-null AND the profile's defaultGain is null, write
  ///   the recommendation through and log it.
  /// - Same for defaultOffset.
  /// - Existing user-set values are never overwritten.
  /// - Any failure (query failed, no active profile, no profile id) is logged
  ///   and swallowed — the camera is already connected; auto-detect is a
  ///   convenience, not a precondition.
  Future<void> _autoApplyRecommendedCameraSettings(
    String deviceId,
    String deviceName,
  ) async {
    try {
      final activeProfile = _ref.read(activeEquipmentProfileProvider);
      if (activeProfile == null || activeProfile.id == null) {
        // No profile to update. Honest no-op.
        return;
      }

      // If the profile already has BOTH values set, skip the SDK query
      // entirely — there's nothing we'd want to write anyway.
      if (activeProfile.defaultGain != null &&
          activeProfile.defaultOffset != null) {
        return;
      }

      final CameraRecommendedSettings rec;
      try {
        rec = await _backend.cameraGetRecommendedSettings(deviceId);
      } catch (e) {
        logSafely(
          _ref,
          (l) => l.warning(
            'Auto-detect recommended camera settings failed for $deviceName ($deviceId): $e',
            source: 'DeviceService',
          ),
        );
        return;
      }

      // No recommendation available (typical for ASCOM/Alpaca/INDI and
      // Touptek/Player One/Atik/FLI/Moravian). Honest no-op.
      if (rec.unityGain == null && rec.defaultOffset == null) {
        if (rec.notes.isNotEmpty) {
          logSafely(
            _ref,
            (l) => l.info(
              'Camera $deviceName reported no SDK recommendation: ${rec.notes}',
              source: 'DeviceService',
            ),
          );
        }
        return;
      }

      // Decide what to apply. Never overwrite user values.
      final int? newGain = (activeProfile.defaultGain == null)
          ? rec.unityGain
          : null;
      final int? newOffset = (activeProfile.defaultOffset == null)
          ? rec.defaultOffset
          : null;

      if (newGain == null && newOffset == null) {
        // Both already set by the user; surface the recommendation in logs
        // so they can compare manually if interested.
        logSafely(
          _ref,
          (l) => l.info(
            'Camera $deviceName advertised recommendation but profile already populated. '
            'SDK reported: unity_gain=${rec.unityGain}, default_offset=${rec.defaultOffset}. '
            'Notes: ${rec.notes}',
            source: 'DeviceService',
          ),
        );
        return;
      }

      final notifier = _ref.read(equipmentProfilesProvider.notifier);
      final updated = activeProfile.copyWith(
        defaultGain: newGain ?? activeProfile.defaultGain,
        defaultOffset: newOffset ?? activeProfile.defaultOffset,
      );
      try {
        await notifier.saveProfile(updated);
      } catch (e) {
        logSafely(
          _ref,
          (l) => l.warning(
            'Failed to persist auto-detected camera settings to profile ${activeProfile.id}: $e',
            source: 'DeviceService',
          ),
        );
        return;
      }

      // Log clearly per task spec: "Auto-applied recommended gain from
      // camera (X): unity gain at G=Y".
      final logged = <String>[];
      if (newGain != null) {
        logged.add('unity gain G=$newGain');
      }
      if (newOffset != null) {
        logged.add('offset O=$newOffset');
      }
      logSafely(
        _ref,
        (l) => l.info(
          'Auto-applied recommended camera settings from $deviceName: '
          '${logged.join(", ")} (notes: ${rec.notes})',
          source: 'DeviceService',
        ),
      );
    } catch (e) {
      // Belt-and-braces: any unexpected error here must not break the
      // connect flow.
      logSafely(
        _ref,
        (l) => l.warning(
          'Unexpected error in auto-detect recommended settings for $deviceId: $e',
          source: 'DeviceService',
        ),
      );
    }
  }
}
