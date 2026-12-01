import 'package:equatable/equatable.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show DsoType;

enum TargetType {
  galaxy,
  nebula,
  cluster,
  star,
  planet,
  moon,
  comet,
  asteroid,
  other,
}

/// The target type a catalog object of [type] is.
TargetType targetTypeForDso(DsoType type) {
  switch (type) {
    case DsoType.galaxy:
    case DsoType.galaxyPair:
    case DsoType.galaxyTriplet:
    case DsoType.galaxyGroup:
      return TargetType.galaxy;
    case DsoType.nebula:
    case DsoType.emissionNebula:
    case DsoType.reflectionNebula:
    case DsoType.planetaryNebula:
    case DsoType.darkNebula:
    case DsoType.hiiRegion:
    case DsoType.supernova:
      return TargetType.nebula;
    case DsoType.openCluster:
    case DsoType.globularCluster:
    case DsoType.clusterWithNebulosity:
    case DsoType.clusterWithEmissionNebula:
    case DsoType.clusterWithReflectionNebula:
    case DsoType.association:
    case DsoType.starCloud:
      return TargetType.cluster;
    case DsoType.star:
    case DsoType.doubleStar:
    case DsoType.nova:
      return TargetType.star;
    default:
      return TargetType.other;
  }
}

/// The target type an object-type text ("Spiral galaxy", "Comet") names;
/// null for no text.
TargetType? targetTypeForObjectType(String? objectType) {
  final normalized = objectType?.toLowerCase().trim();
  if (normalized == null || normalized.isEmpty) return null;
  if (normalized.contains('galaxy')) return TargetType.galaxy;
  if (normalized.contains('nebula')) return TargetType.nebula;
  if (normalized.contains('cluster')) return TargetType.cluster;
  if (normalized.contains('star')) return TargetType.star;
  if (normalized.contains('planet')) return TargetType.planet;
  if (normalized.contains('moon')) return TargetType.moon;
  if (normalized.contains('comet')) return TargetType.comet;
  if (normalized.contains('asteroid')) return TargetType.asteroid;
  return TargetType.other;
}

extension TargetTypeExtension on TargetType {
  String get displayName {
    switch (this) {
      case TargetType.galaxy:
        return 'Galaxy';
      case TargetType.nebula:
        return 'Nebula';
      case TargetType.cluster:
        return 'Cluster';
      case TargetType.star:
        return 'Star';
      case TargetType.planet:
        return 'Planet';
      case TargetType.moon:
        return 'Moon';
      case TargetType.comet:
        return 'Comet';
      case TargetType.asteroid:
        return 'Asteroid';
      case TargetType.other:
        return 'Other';
    }
  }

  String get icon {
    switch (this) {
      case TargetType.galaxy:
        return 'galaxy';
      case TargetType.nebula:
        return 'cloud';
      case TargetType.cluster:
        return 'stars';
      case TargetType.star:
        return 'star';
      case TargetType.planet:
        return 'planet';
      case TargetType.moon:
        return 'moon';
      case TargetType.comet:
        return 'comet';
      case TargetType.asteroid:
        return 'rock';
      case TargetType.other:
        return 'sparkles';
    }
  }
}

class CelestialTarget extends Equatable {
  final int? id;
  final String name;
  final String? catalogId;
  final String? description;
  final double raHours;
  final double decDegrees;
  final TargetType objectType;
  final double? magnitude;
  final String? constellation;
  final double? sizeArcmin;
  final bool isFavorite;
  final int priority;
  final int capturedSubs;
  final double totalIntegrationSecs;
  final String? filterProgress; // JSON: {"L": 30, "R": 20, ...}
  final String? notes;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const CelestialTarget({
    this.id,
    required this.name,
    this.catalogId,
    this.description,
    required this.raHours,
    required this.decDegrees,
    this.objectType = TargetType.other,
    this.magnitude,
    this.constellation,
    this.sizeArcmin,
    this.isFavorite = false,
    this.priority = 0,
    this.capturedSubs = 0,
    this.totalIntegrationSecs = 0,
    this.filterProgress,
    this.notes,
    this.createdAt,
    this.updatedAt,
  });

  String get integrationFormatted {
    final hours = (totalIntegrationSecs / 3600).floor();
    final minutes = ((totalIntegrationSecs % 3600) / 60).floor();
    return '${hours}h ${minutes}m';
  }

  CelestialTarget copyWith({
    int? id,
    String? name,
    String? catalogId,
    String? description,
    double? raHours,
    double? decDegrees,
    TargetType? objectType,
    double? magnitude,
    String? constellation,
    double? sizeArcmin,
    bool? isFavorite,
    int? priority,
    int? capturedSubs,
    double? totalIntegrationSecs,
    String? filterProgress,
    String? notes,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return CelestialTarget(
      id: id ?? this.id,
      name: name ?? this.name,
      catalogId: catalogId ?? this.catalogId,
      description: description ?? this.description,
      raHours: raHours ?? this.raHours,
      decDegrees: decDegrees ?? this.decDegrees,
      objectType: objectType ?? this.objectType,
      magnitude: magnitude ?? this.magnitude,
      constellation: constellation ?? this.constellation,
      sizeArcmin: sizeArcmin ?? this.sizeArcmin,
      isFavorite: isFavorite ?? this.isFavorite,
      priority: priority ?? this.priority,
      capturedSubs: capturedSubs ?? this.capturedSubs,
      totalIntegrationSecs: totalIntegrationSecs ?? this.totalIntegrationSecs,
      filterProgress: filterProgress ?? this.filterProgress,
      notes: notes ?? this.notes,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  List<Object?> get props => [
    id,
    name,
    catalogId,
    description,
    raHours,
    decDegrees,
    objectType,
    magnitude,
    constellation,
    sizeArcmin,
    isFavorite,
    priority,
    capturedSubs,
    totalIntegrationSecs,
    filterProgress,
    notes,
    createdAt,
    updatedAt,
  ];
}
