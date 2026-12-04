import 'dart:convert';

import '../database/daos/settings_dao.dart';

/// Choices frozen into each build, independent of later preference changes.
class DarkroomProcessingOptions {
  const DarkroomProcessingOptions({
    this.normalization = 'global',
    this.drizzleScale = 0,
    this.pixfrac = .9,
    this.temporalFlats = false,
  });

  final String normalization;

  /// Zero means conventional registration; 1–4 select drizzle output scale.
  final int drizzleScale;
  final double pixfrac;
  final bool temporalFlats;
  int get outputScale => drizzleScale == 0 ? 1 : drizzleScale;

  factory DarkroomProcessingOptions.fromJson(Map value) {
    final normalization = value['normalization'] ?? 'global';
    final scale = value['drizzleScale'] ?? 0;
    final fraction = value['pixfrac'] ?? .9;
    final temporal = value['temporalFlats'] ?? false;
    if (temporal is! bool) {
      throw const FormatException('Invalid Temporal Flats option.');
    }
    if (!['global', 'local'].contains(normalization) ||
        scale is! int ||
        scale < 0 ||
        scale > 4 ||
        fraction is! num ||
        !fraction.isFinite ||
        fraction < .5 ||
        fraction > 1) {
      throw const FormatException('Invalid normalization or drizzle options.');
    }
    return DarkroomProcessingOptions(
      normalization: normalization as String,
      drizzleScale: scale,
      pixfrac: fraction.toDouble(),
      temporalFlats: temporal,
    );
  }

  Map<String, dynamic> toJson() => {
    'normalization': normalization,
    'drizzleScale': drizzleScale,
    'pixfrac': pixfrac,
    if (temporalFlats) 'temporalFlats': true,
  };
  Map<String, dynamic> get nativeNormalization => {
    'enabled': true,
    'mode': normalization,
    if (normalization == 'local') ...{'localRows': 8, 'localCols': 8},
  };
  Map<String, dynamic>? get nativeDrizzle =>
      drizzleScale == 0 ? null : {'scale': drizzleScale, 'pixfrac': pixfrac};

  DarkroomProcessingOptions copyWith({
    String? normalization,
    int? drizzleScale,
    double? pixfrac,
    bool? temporalFlats,
  }) => DarkroomProcessingOptions.fromJson({
    ...toJson(),
    if (normalization != null) 'normalization': normalization,
    if (drizzleScale != null) 'drizzleScale': drizzleScale,
    if (pixfrac != null) 'pixfrac': pixfrac,
    if (temporalFlats != null) 'temporalFlats': temporalFlats,
  });

  static const settingsKey = 'darkroom.processing.options';
  static Future<DarkroomProcessingOptions> load(SettingsDao dao) async {
    final raw = await dao.getSetting(settingsKey);
    return raw == null
        ? const DarkroomProcessingOptions()
        : DarkroomProcessingOptions.fromJson(jsonDecode(raw) as Map);
  }

  @override
  bool operator ==(Object other) =>
      other is DarkroomProcessingOptions &&
      other.normalization == normalization &&
      other.drizzleScale == drizzleScale &&
      other.pixfrac == pixfrac &&
      other.temporalFlats == temporalFlats;

  @override
  int get hashCode =>
      Object.hash(normalization, drizzleScale, pixfrac, temporalFlats);
}
