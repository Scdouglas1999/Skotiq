/// Plain request bodies of the framing, planetarium and atlas routes
/// (`FramingApi`, `PlanetariumApi`, `AtlasApi`).
library;

import 'request_body.dart';

/// `POST /api/framing/sync` and `/api/planetarium/sync-to`: the mount is told
/// it points at [ra] hours, [dec] degrees.
class SkySyncRequest {
  const SkySyncRequest({required this.ra, required this.dec});

  final double ra;
  final double dec;

  Map<String, Object?> toJson() => {'ra': ra, 'dec': dec};

  factory SkySyncRequest.fromBody(RequestBody body) => SkySyncRequest(
    ra: body.requireDouble('ra', min: 0, max: 24),
    dec: body.requireDouble('dec', min: -90, max: 90),
  );
}

/// `POST /api/framing/rotate-to`: the rotator's [angle] in degrees.
class RotateToRequest {
  const RotateToRequest({required this.angle});

  final double angle;

  Map<String, Object?> toJson() => {'angle': angle};

  factory RotateToRequest.fromBody(RequestBody body) =>
      RotateToRequest(angle: body.requireDouble('angle'));
}

/// `POST /api/framing/set-target`: the target framing shows.
class FramingTargetRequest {
  const FramingTargetRequest({
    required this.ra,
    required this.dec,
    required this.name,
  });

  final double ra;
  final double dec;
  final String name;

  Map<String, Object?> toJson() => {'ra': ra, 'dec': dec, 'name': name};

  factory FramingTargetRequest.fromBody(RequestBody body) =>
      FramingTargetRequest(
        ra: body.requireDouble('ra', min: 0, max: 24),
        dec: body.requireDouble('dec', min: -90, max: 90),
        name: body.requireString('name'),
      );
}

/// `POST /api/framing/save`: a framing saved onto a new target, or onto
/// [targetId].
class SaveFramingRequest {
  const SaveFramingRequest({
    required this.ra,
    required this.dec,
    required this.positionAngle,
    required this.name,
    this.targetId,
  });

  final double ra;
  final double dec;
  final double positionAngle;
  final String name;
  final int? targetId;

  Map<String, Object?> toJson() => {
    'ra': ra,
    'dec': dec,
    'positionAngle': positionAngle,
    'name': name,
    'targetId': ?targetId,
  };

  factory SaveFramingRequest.fromBody(RequestBody body) => SaveFramingRequest(
    ra: body.requireDouble('ra', min: 0, max: 24),
    dec: body.requireDouble('dec', min: -90, max: 90),
    positionAngle: body.requireDouble('positionAngle', min: 0, max: 360),
    name: body.requireString('name'),
    targetId: body.optionalInt('targetId', min: 1),
  );
}

/// `POST /api/observing-lists`.
class ObservingListCreateRequest {
  const ObservingListCreateRequest({required this.name, this.description});

  final String name;
  final String? description;

  Map<String, Object?> toJson() => {'name': name, 'description': ?description};

  factory ObservingListCreateRequest.fromBody(RequestBody body) =>
      ObservingListCreateRequest(
        name: body.requireString('name'),
        description: body.optionalString('description'),
      );
}

/// `POST /api/observing-lists/duplicate`.
class ObservingListDuplicateRequest {
  const ObservingListDuplicateRequest({required this.sourceId});

  final int sourceId;

  Map<String, Object?> toJson() => {'sourceId': sourceId};

  factory ObservingListDuplicateRequest.fromBody(RequestBody body) =>
      ObservingListDuplicateRequest(
        sourceId: body.requireInt('sourceId', min: 1),
      );
}

/// `POST /api/observing-lists/items`: an object added to list [listId]. The
/// position and size are kept and drive later planning, so each is bounded
/// to its physical range (RA hours, Dec degrees, magnitude -30..40).
class ObservingListItemRequest {
  const ObservingListItemRequest({
    required this.listId,
    required this.objectName,
    this.catalogId,
    this.objectType,
    required this.ra,
    required this.dec,
    this.magnitude,
    this.sizeArcmin,
    this.notes,
  });

  final int listId;
  final String objectName;
  final String? catalogId;
  final String? objectType;
  final double ra;
  final double dec;
  final double? magnitude;
  final double? sizeArcmin;
  final String? notes;

  Map<String, Object?> toJson() => {
    'listId': listId,
    'objectName': objectName,
    'catalogId': ?catalogId,
    'objectType': ?objectType,
    'ra': ra,
    'dec': dec,
    'magnitude': ?magnitude,
    'sizeArcmin': ?sizeArcmin,
    'notes': ?notes,
  };

  factory ObservingListItemRequest.fromBody(RequestBody body) =>
      ObservingListItemRequest(
        listId: body.requireInt('listId', min: 1),
        objectName: body.requireString('objectName'),
        catalogId: body.optionalString('catalogId'),
        objectType: body.optionalString('objectType'),
        ra: body.requireDouble('ra', min: 0, max: 24),
        dec: body.requireDouble('dec', min: -90, max: 90),
        magnitude: body.optionalDouble('magnitude', min: -30, max: 40),
        sizeArcmin: body.optionalDouble('sizeArcmin', min: 0),
        notes: body.optionalString('notes'),
      );
}

/// `POST /api/observing-lists/items/update-notes`; null [notes] clears them.
class ObservingListItemNotesRequest {
  const ObservingListItemNotesRequest({required this.itemId, this.notes});

  final int itemId;
  final String? notes;

  Map<String, Object?> toJson() => {'itemId': itemId, 'notes': notes};

  factory ObservingListItemNotesRequest.fromBody(RequestBody body) =>
      ObservingListItemNotesRequest(
        itemId: body.requireInt('itemId', min: 1),
        notes: body.optionalString('notes'),
      );
}

/// `AtlasApi.createRegion`: a named circle of sky in the host's atlas.
/// [kind] is `custom` (the default) or `target`, which needs [targetId].
class AtlasRegionCreateRequest {
  const AtlasRegionCreateRequest({
    required this.name,
    required this.centerRaDeg,
    required this.centerDecDeg,
    required this.radiusDeg,
    this.kind = 'custom',
    this.targetId,
  });

  final String name;
  final double centerRaDeg;
  final double centerDecDeg;
  final double radiusDeg;
  final String kind;
  final int? targetId;

  Map<String, Object?> toJson() => {
    'name': name,
    'centerRaDeg': centerRaDeg,
    'centerDecDeg': centerDecDeg,
    'radiusDeg': radiusDeg,
    'kind': kind,
    'targetId': ?targetId,
  };

  /// The name is trimmed and must not be blank; the radius is in (0, 180].
  factory AtlasRegionCreateRequest.fromBody(RequestBody body) {
    final name = body.requireString('name', maxLength: 200).trim();
    if (name.isEmpty) {
      throw BadRequestError(
        field: 'name',
        expected: 'non-empty string',
        message: 'name cannot be empty',
      );
    }
    final centerRaDeg = body.requireDouble('centerRaDeg', min: 0, max: 360);
    final centerDecDeg = body.requireDouble('centerDecDeg', min: -90, max: 90);
    final radiusDeg = body.requireDouble('radiusDeg', max: 180);
    if (radiusDeg <= 0) {
      throw BadRequestError(
        field: 'radiusDeg',
        expected: 'number in (0, 180]',
        message: 'radiusDeg must be greater than zero and at most 180',
      );
    }
    final kind = body.optionalString('kind')?.trim() ?? 'custom';
    if (kind != 'custom' && kind != 'target') {
      throw BadRequestError(
        field: 'kind',
        expected: 'custom or target',
        message: 'kind must be "custom" or "target"',
      );
    }
    final targetId = body.optionalInt('targetId', min: 1);
    if (kind == 'target' && targetId == null) {
      throw BadRequestError(
        field: 'targetId',
        expected: 'positive integer for a target region',
        message: 'targetId is required when kind is "target"',
      );
    }
    return AtlasRegionCreateRequest(
      name: name,
      centerRaDeg: centerRaDeg,
      centerDecDeg: centerDecDeg,
      radiusDeg: radiusDeg,
      kind: kind,
      targetId: targetId,
    );
  }
}
