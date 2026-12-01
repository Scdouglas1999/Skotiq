/// Validation and parsing of equipment-profile input: both profile editors
/// (the equipment `ProfileEditorDialog` and the Settings › Equipment Profiles
/// inline editor) read their fields here, and the check of a
/// `POST /api/profiles` body (`database/rows/equipment_profile_body_check.dart`)
/// applies the same rules.
library;

import 'optical_train_limits.dart';

/// Field/range limits shared by every profile-edit surface.
class EquipmentProfileLimits {
  const EquipmentProfileLimits._();

  /// Matches the Drift `equipment_profiles.name` column, `text(min: 1,
  /// max: 100)` — validating here keeps a too-long name from reaching the DB
  /// as an opaque constraint failure.
  static const int nameMinLength = 1;
  static const int nameMaxLength = 100;

  /// Square/independent binning factors the editors offer in their dropdowns.
  static const int binningMin = 1;
  static const int binningMax = 4;

  /// Canonical plate-solve/centering exposure window (seconds). Mirrors the
  /// `0.001..86400` range already enforced by centering and headless
  /// sequencing (see `secondary_rig_provider`).
  static const double centeringExposureMinSeconds = 0.001;
  static const double centeringExposureMaxSeconds = 86400.0;
}

/// Outcome of parsing one profile field: either a normalized [value] or an
/// [error] message. `error == null` means success — and [value] (which may be
/// a legitimate `null` for an optional field left blank) is then authoritative.
class ProfileFieldResult<T> {
  final T? value;
  final String? error;

  const ProfileFieldResult.ok(this.value) : error = null;
  const ProfileFieldResult.fail(String this.error) : value = null;

  bool get isValid => error == null;
}

/// A single filter row as typed in an editor: the raw name and offset strings.
class ProfileFilterRowInput {
  final String name;
  final String offset;

  const ProfileFilterRowInput({required this.name, required this.offset});
}

/// Normalized filter configuration: ordered [names] and the non-zero focus
/// [offsets] keyed by name. A zero offset is the default, so it is omitted from
/// the map (an absent entry reads back as `0`), matching the long-standing
/// on-disk encoding.
class ProfileFilterConfig {
  final List<String> names;
  final Map<String, int> offsets;

  const ProfileFilterConfig(this.names, this.offsets);
}

/// Outcome of validating a full set of filter rows: either a normalized
/// [config] or one message per rejected row in [errors].
class ProfileFilterResult {
  final ProfileFilterConfig? config;
  final List<String> errors;

  const ProfileFilterResult.ok(ProfileFilterConfig this.config)
    : errors = const [];
  const ProfileFilterResult.fail(this.errors) : config = null;

  bool get isValid => config != null;
}

/// Pure parsers/validators for the equipment-profile fields. Every method is
/// static and side-effect free so it can run from a widget, a headless handler,
/// or a unit test identically.
class ProfileValidator {
  const ProfileValidator._();

  /// Profile name: trimmed, required, and 1..100 characters (the Drift schema
  /// bound). Returns the trimmed name on success.
  static ProfileFieldResult<String> parseName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const ProfileFieldResult.fail('Profile name is required');
    }
    if (trimmed.length > EquipmentProfileLimits.nameMaxLength) {
      return const ProfileFieldResult.fail(
        'Profile name must be '
        '${EquipmentProfileLimits.nameMaxLength} characters or fewer',
      );
    }
    return ProfileFieldResult.ok(trimmed);
  }

  /// Typed focal length (mm) as entered in an editor. Blank means
  /// "unspecified" and maps to the model's `0` sentinel; any other value must
  /// be finite, strictly positive, and inside [OpticalTrainLimits].
  static ProfileFieldResult<double> parseFocalLength(String raw) => _parseOptic(
    raw,
    label: 'Focal length',
    min: OpticalTrainLimits.minFocalLengthMm,
    max: OpticalTrainLimits.maxFocalLengthMm,
  );

  /// Typed aperture (mm) as entered in an editor. Same contract as
  /// [parseFocalLength], bounded by [OpticalTrainLimits].
  static ProfileFieldResult<double> parseAperture(String raw) => _parseOptic(
    raw,
    label: 'Aperture',
    min: OpticalTrainLimits.minApertureMm,
    max: OpticalTrainLimits.maxApertureMm,
  );

  /// Optics (focal length / aperture). These are optional because `0` means
  /// "unspecified" in the model, so a blank field maps to `0`. A non-blank
  /// value must parse as a finite, strictly-positive number; malformed or
  /// `<= 0` input is rejected rather than silently collapsed to `0`.
  ///
  /// The plausibility bound is what stops a fat-fingered `999999999` mm from
  /// reaching the FITS `FOCALLEN` card and the plate-solve field-of-view
  /// estimate. Bounds are never passed in by a caller — each public wrapper
  /// hardwires the shared [OpticalTrainLimits] constant for its field, so no
  /// surface can drift to a looser range of its own.
  static ProfileFieldResult<double> _parseOptic(
    String raw, {
    required String label,
    required double min,
    required double max,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const ProfileFieldResult.ok(0.0);
    final parsed = double.tryParse(trimmed);
    if (parsed == null || !parsed.isFinite || parsed <= 0) {
      return ProfileFieldResult.fail(
        '$label must be a positive number (leave blank if unknown)',
      );
    }
    if (parsed < min || parsed > max) {
      return ProfileFieldResult.fail(
        '$label must be between ${limitText(min)} and ${limitText(max)} mm',
      );
    }
    return ProfileFieldResult.ok(parsed);
  }

  /// Cross-field plausibility for a profile's optical train, delegated wholesale
  /// to [OpticalTrainLimits.validate] so the bounds AND the messages are the
  /// ones every other surface uses. Returns the first problem, or null.
  ///
  /// A profile may legitimately leave optics unspecified (`0` focal length
  /// and/or `0` aperture, `null` pixel size), which the shared validator has no
  /// concept of — it treats every field as required. Rather than re-implement
  /// its checks with a different notion of "optional", an unspecified field is
  /// filled with a stand-in that is guaranteed in-range:
  ///
  /// * a missing partner in the focal-length/aperture pair is derived by
  ///   clamping the supplied side into the partner's own range, which always
  ///   yields an f-ratio in `[1, 10]` — inside the shared f-ratio window, so
  ///   the substitution can never be the reason validation fails;
  /// * when both sides are missing, both take their range minimum (f/1);
  /// * a missing pixel size takes a real sensor pitch.
  ///
  /// The consequence is that only a value the caller actually supplied can
  /// produce an error, and the f-ratio sanity check runs exactly when both
  /// sides of the pair are known.
  static String? validateOpticalTrain({
    required double focalLengthMm,
    required double apertureMm,
    double? pixelSizeMicrons,
  }) {
    final hasFocal = focalLengthMm > 0;
    final hasAperture = apertureMm > 0;
    if (!hasFocal && !hasAperture && pixelSizeMicrons == null) return null;

    final double effectiveFocal;
    final double effectiveAperture;
    if (hasFocal && hasAperture) {
      effectiveFocal = focalLengthMm;
      effectiveAperture = apertureMm;
    } else if (hasFocal) {
      effectiveFocal = focalLengthMm;
      effectiveAperture = focalLengthMm.clamp(
        OpticalTrainLimits.minApertureMm,
        OpticalTrainLimits.maxApertureMm,
      );
    } else if (hasAperture) {
      effectiveFocal = apertureMm.clamp(
        OpticalTrainLimits.minFocalLengthMm,
        OpticalTrainLimits.maxFocalLengthMm,
      );
      effectiveAperture = apertureMm;
    } else {
      effectiveFocal = OpticalTrainLimits.minFocalLengthMm;
      effectiveAperture = OpticalTrainLimits.minApertureMm;
    }

    return OpticalTrainLimits.validate(
      focalLengthMm: effectiveFocal,
      apertureMm: effectiveAperture,
      pixelSizeMicrons: pixelSizeMicrons ?? _standInPixelSizeMicrons,
      reducerFactor: _standInReducerFactor,
    );
  }

  /// Pixel pitch of an IMX571 — a real sensor, used only as an in-range
  /// stand-in when a profile carries no pixel size.
  static const double _standInPixelSizeMicrons = 3.76;

  /// A profile row has no reducer field; `1.0` is "no reducer" and is inside
  /// the shared reducer range.
  static const double _standInReducerFactor = 1.0;

  /// Trim a trailing `.0` so a bound reads as `50000` rather than `50000.0`.
  static String limitText(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toString();

  /// Optional whole non-negative integer (camera gain / offset). Blank maps to
  /// `null`; a non-blank value must be a whole integer `>= 0`. No upper bound
  /// is invented here — no connected-camera capability is authoritative at
  /// edit time.
  static ProfileFieldResult<int?> parseOptionalWholeNonNegative(
    String raw, {
    required String label,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const ProfileFieldResult.ok(null);
    final parsed = int.tryParse(trimmed);
    if (parsed == null || parsed < 0) {
      return ProfileFieldResult.fail(
        '$label must be a whole number of 0 or more',
      );
    }
    return ProfileFieldResult.ok(parsed);
  }

  /// Optional cooling target (°C). Blank maps to `null`; a non-blank value must
  /// be finite. No range clamp — cameras' safe cooling deltas vary widely and
  /// no canonical range exists, so only malformed/non-finite input is rejected.
  static ProfileFieldResult<double?> parseCoolingTarget(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const ProfileFieldResult.ok(null);
    final parsed = double.tryParse(trimmed);
    if (parsed == null || !parsed.isFinite) {
      return const ProfileFieldResult.fail(
        'Cooling target must be a number in °C',
      );
    }
    return ProfileFieldResult.ok(parsed);
  }

  /// Optional default centering exposure (seconds). Blank maps to `null`; a
  /// non-blank value must be finite and within the canonical `0.001..86400 s`
  /// window enforced by centering/headless sequencing.
  static ProfileFieldResult<double?> parseCenteringExposure(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const ProfileFieldResult.ok(null);
    final parsed = double.tryParse(trimmed);
    if (parsed == null ||
        !parsed.isFinite ||
        parsed < EquipmentProfileLimits.centeringExposureMinSeconds ||
        parsed > EquipmentProfileLimits.centeringExposureMaxSeconds) {
      return const ProfileFieldResult.fail(
        'Centering exposure must be between 0.001 and 86400 seconds',
      );
    }
    return ProfileFieldResult.ok(parsed);
  }

  /// Binning factor: must be one of the offered `1..4` values.
  static ProfileFieldResult<int> parseBinning(
    int value, {
    String label = 'Binning',
  }) {
    if (value < EquipmentProfileLimits.binningMin ||
        value > EquipmentProfileLimits.binningMax) {
      return ProfileFieldResult.fail('$label must be between 1 and 4');
    }
    return ProfileFieldResult.ok(value);
  }

  /// Validate and normalize a full set of filter rows.
  ///
  /// Rules:
  /// - A blank-name row is dropped only when its offset is also effectively
  ///   blank/default (empty or `0`). A blank name paired with a non-zero or
  ///   otherwise non-blank offset is rejected, so a legitimate offset is never
  ///   silently orphaned.
  /// - Names are de-duplicated case-insensitively, matching how filter
  ///   selection resolves a filter to a wheel slot (`filter_rules`).
  /// - Each non-blank offset must be a whole signed integer; negative focus
  ///   offsets are preserved. A malformed offset is rejected rather than
  ///   coerced to `0`.
  static ProfileFilterResult parseFilterRows(List<ProfileFilterRowInput> rows) {
    final names = <String>[];
    final offsets = <String, int>{};
    final seen = <String>{};
    final errors = <String>[];

    for (var i = 0; i < rows.length; i++) {
      final label = 'Filter ${i + 1}';
      final name = rows[i].name.trim();
      final rawOffset = rows[i].offset.trim();

      if (name.isEmpty) {
        // Omit a blank row only when its offset carries no information.
        final isDefaultOffset =
            rawOffset.isEmpty || int.tryParse(rawOffset) == 0;
        if (!isDefaultOffset) {
          errors.add('$label has a focus offset but no filter name');
        }
        continue;
      }

      if (!seen.add(name.toLowerCase())) {
        errors.add('Duplicate filter name "$name"');
        continue;
      }

      int offset;
      if (rawOffset.isEmpty) {
        offset = 0;
      } else {
        final parsed = int.tryParse(rawOffset);
        if (parsed == null) {
          errors.add('$label focus offset must be a whole number');
          continue;
        }
        offset = parsed;
      }

      names.add(name);
      if (offset != 0) offsets[name] = offset;
    }

    if (errors.isNotEmpty) return ProfileFilterResult.fail(errors);
    return ProfileFilterResult.ok(ProfileFilterConfig(names, offsets));
  }
}
