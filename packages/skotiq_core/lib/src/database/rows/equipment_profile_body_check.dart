import 'dart:convert';

import '../../models/equipment_profile_validation.dart';
import '../../models/meridian_flip_settings.dart';
import '../../models/optical_train_limits.dart';
import '../database.dart';

/// Why `POST /api/profiles` refuses the row [p] a body describes, with the
/// body's camera [pixelSize]; null when it may be stored. The editors' rules,
/// so a remote caller cannot store what the editors refuse.
String? postedProfileError(DbEquipmentProfile p, {double? pixelSize}) {
  final nameResult = ProfileValidator.parseName(p.name);
  if (!nameResult.isValid) return nameResult.error;

  final telescopeFocalLength = p.telescopeFocalLength;
  final telescopeAperture = p.telescopeAperture;
  for (final (label, value) in <(String, double?)>[
    ('Focal length', p.focalLength),
    ('Aperture', p.aperture),
    ('Telescope focal length', telescopeFocalLength),
    ('Telescope aperture', telescopeAperture),
  ]) {
    if (value != null && (!value.isFinite || value < 0)) {
      return '$label must be a non-negative number';
    }
  }

  final focalRatio = p.focalRatio;
  if (focalRatio != null && (!focalRatio.isFinite || focalRatio <= 0)) {
    return 'Focal ratio must be a positive finite number';
  }

  if (pixelSize != null && (!pixelSize.isFinite || pixelSize <= 0)) {
    return 'Pixel size must be a positive finite number';
  }

  // The optics reach the FITS `FOCALLEN` card and the plate-solve field
  // estimate.
  final trainError = ProfileValidator.validateOpticalTrain(
    focalLengthMm: p.focalLength,
    apertureMm: p.aperture,
    pixelSizeMicrons: pixelSize,
  );
  if (trainError != null) return trainError;

  // The editor fills the form's focal length from the telescope pair; an
  // absent value is "not set", like 0.
  final telescopeError = switch ((telescopeFocalLength, telescopeAperture)) {
    (null, null) => null,
    (final double focal, null) => ProfileValidator.validateOpticalTrain(
      focalLengthMm: focal,
      apertureMm: 0,
    ),
    (null, final double aperture) => ProfileValidator.validateOpticalTrain(
      focalLengthMm: 0,
      apertureMm: aperture,
    ),
    (final double focal, final double aperture) =>
      ProfileValidator.validateOpticalTrain(
        focalLengthMm: focal,
        apertureMm: aperture,
      ),
  };
  if (telescopeError != null) return 'Telescope: $telescopeError';

  if (focalRatio != null &&
      (focalRatio < OpticalTrainLimits.minFRatio ||
          focalRatio > OpticalTrainLimits.maxFRatio)) {
    return 'Focal ratio must be between '
        'f/${ProfileValidator.limitText(OpticalTrainLimits.minFRatio)} '
        'and f/${ProfileValidator.limitText(OpticalTrainLimits.maxFRatio)}';
  }

  if (p.defaultGain != null && p.defaultGain! < 0) {
    return 'Gain must be a whole number of 0 or more';
  }
  if (p.defaultOffset != null && p.defaultOffset! < 0) {
    return 'Offset must be a whole number of 0 or more';
  }

  final cooling = p.defaultCoolingTemp;
  if (cooling != null && !cooling.isFinite) {
    return 'Cooling target must be a finite number';
  }

  final centering = p.defaultCenteringExposure;
  if (centering != null &&
      (!centering.isFinite ||
          centering < EquipmentProfileLimits.centeringExposureMinSeconds ||
          centering > EquipmentProfileLimits.centeringExposureMaxSeconds)) {
    return 'Centering exposure must be between 0.001 and 86400 seconds';
  }

  final binXResult = ProfileValidator.parseBinning(
    p.defaultBinX,
    label: 'Binning X',
  );
  if (!binXResult.isValid) return binXResult.error;
  final binYResult = ProfileValidator.parseBinning(
    p.defaultBinY,
    label: 'Binning Y',
  );
  if (!binYResult.isValid) return binYResult.error;

  final filterError = _filterNamesError(p.filterNames);
  if (filterError != null) return filterError;

  final offsetError = _focusOffsetsError(p.filterFocusOffsets, p.filterNames);
  if (offsetError != null) return offsetError;

  final meridianError = _meridianFlipOverridesError(p.meridianFlipOverrides);
  if (meridianError != null) return meridianError;

  if (p.sortOrder < 0) return 'Sort order must be 0 or more';
  return null;
}

/// The filter names: a JSON array of distinct (ignoring case), non-blank
/// names; null or empty is no filters.
String? _filterNamesError(String? filterNamesJson) {
  if (filterNamesJson == null || filterNamesJson.trim().isEmpty) return null;

  Object? decoded;
  try {
    decoded = jsonDecode(filterNamesJson);
  } on FormatException {
    return 'filterNames must be a JSON array of names';
  }
  if (decoded is! List) {
    return 'filterNames must be a JSON array of names';
  }

  final seen = <String>{};
  for (final entry in decoded) {
    if (entry is! String || entry.trim().isEmpty) {
      return 'Every filter name must be a non-empty string';
    }
    if (!seen.add(entry.trim().toLowerCase())) {
      return 'Duplicate filter name "${entry.trim()}"';
    }
  }
  return null;
}

/// The focus offsets: a JSON object from a configured filter's name to a
/// whole signed number of steps.
String? _focusOffsetsError(String? offsetsJson, String? filterNamesJson) {
  if (offsetsJson == null || offsetsJson.trim().isEmpty) return null;

  Object? decodedOffsets;
  try {
    decodedOffsets = jsonDecode(offsetsJson);
  } on FormatException {
    return 'filterFocusOffsets must be a JSON object of whole numbers';
  }
  if (decodedOffsets is! Map<String, dynamic>) {
    return 'filterFocusOffsets must be a JSON object of whole numbers';
  }

  final configured = <String>{};
  if (filterNamesJson != null && filterNamesJson.trim().isNotEmpty) {
    final decodedNames = jsonDecode(filterNamesJson) as List<dynamic>;
    configured.addAll(decodedNames.cast<String>().map((name) => name.trim()));
  }

  for (final entry in decodedOffsets.entries) {
    final name = entry.key.trim();
    if (name.isEmpty) return 'Filter focus-offset names must not be blank';
    if (entry.value is! int) {
      return 'Focus offset for "$name" must be a whole number';
    }
    if (!configured.contains(name)) {
      return 'Focus offset references unknown filter "$name"';
    }
  }
  return null;
}

/// The meridian-flip overrides: a partial JSON object of the global settings
/// that the global settings' own rules accept.
String? _meridianFlipOverridesError(String? overridesJson) {
  if (overridesJson == null || overridesJson.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(overridesJson);
    if (decoded is! Map<String, dynamic>) {
      return 'meridianFlipOverrides must be a JSON object';
    }
    final settings = MeridianFlipSettings.fromJson(decoded);
    final scalars = <double>[
      settings.minutesPastMeridian,
      settings.minutesBeforeLimit,
      settings.hourAngleThreshold,
      settings.trackingLimitWaitMinutes,
      settings.pauseBeforeMeridianMinutes,
      settings.settleTimeSeconds,
      ...settings.retryDelaysSeconds,
    ];
    if (scalars.any((value) => !value.isFinite)) {
      return 'Meridian flip override values must be finite';
    }
    final errors = settings.validate();
    if (errors.isNotEmpty) return errors.first;
  } on Object {
    return 'meridianFlipOverrides contains invalid values';
  }
  return null;
}
