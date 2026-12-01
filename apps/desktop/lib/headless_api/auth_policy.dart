import 'dart:collection';

import 'package:skotiq_remote_protocol/wire.dart';

const Set<String> _viewAliases = {'view', 'view-only', 'readonly', 'read-only'};

/// The coarse scope a token spec names: view, control or admin. Never
/// [ApiScope.public], which no credential holds.
ApiScope? parseTokenScope(String? value) {
  final name = value?.trim().toLowerCase();
  if (_viewAliases.contains(name)) return ApiScope.view;
  return switch (name) {
    'control' || 'imaging-control' || 'imaging' => ApiScope.control,
    'admin' => ApiScope.admin,
    _ => null,
  };
}

/// Access level on a single [ApiResource]. `view` reads state, `control`
/// reads + mutates. `none` is the absence of any grant for the resource.
enum HeadlessAccessLevel { none, view, control }

HeadlessAccessLevel? parseHeadlessAccessLevel(String? value) {
  final name = value?.trim().toLowerCase();
  if (_viewAliases.contains(name)) return HeadlessAccessLevel.view;
  return name == 'control' ? HeadlessAccessLevel.control : null;
}

/// The access a single endpoint demands. Produced by
/// [HeadlessAuthPolicy.requiredCapabilityFor] from the (still authoritative)
/// route-metadata decision tree, and checked against a presented
/// [HeadlessAuthGrant].
class RouteCapability {
  final ApiResource resource;
  final HeadlessAccessLevel level;

  /// Requires an admin grant regardless of [resource]/[level].
  final bool adminOnly;

  /// Satisfiable by any grant (the public surface, e.g. `GET /api/info`).
  final bool public;

  const RouteCapability(
    this.resource,
    this.level, {
    this.adminOnly = false,
    this.public = false,
  });

  const RouteCapability.public()
    : resource = ApiResource.info,
      level = HeadlessAccessLevel.none,
      adminOnly = false,
      public = true;

  const RouteCapability.admin(this.resource)
    : level = HeadlessAccessLevel.none,
      adminOnly = true,
      public = false;
}

/// An immutable capability set granted to a bearer token: an access level per
/// [ApiResource] plus an [isAdmin] flag that permits everything.
///
/// Three construction paths, all funnelling through [permits] for enforcement:
///   * [HeadlessAuthGrant.fromCoarse] — the back-compat bridge. A legacy
///     `view`/`control`/`admin` scope expands to "every resource at that
///     level" so existing tokens keep their exact reach (pinned by the
///     characterization test over the endpoint catalog).
///   * [HeadlessAuthGrant.forResources] — a fine-grained grant naming only the
///     resources it covers.
///   * [HeadlessAuthGrant.parseSpec] — the single canonical text format reused
///     by config (`SKOTIQ_SCOPED_TOKEN`), pairing (`requestedScope`), and
///     the in-memory paired map so the surfaces never diverge.
class HeadlessAuthGrant {
  final UnmodifiableMapView<ApiResource, HeadlessAccessLevel> levels;
  final bool isAdmin;

  HeadlessAuthGrant._(
    Map<ApiResource, HeadlessAccessLevel> levels,
    this.isAdmin,
  ) : levels = UnmodifiableMapView(levels);

  factory HeadlessAuthGrant.admin() => HeadlessAuthGrant._(const {}, true);

  factory HeadlessAuthGrant.forResources(
    Map<ApiResource, HeadlessAccessLevel> levels, {
    bool isAdmin = false,
  }) {
    final filtered = <ApiResource, HeadlessAccessLevel>{};
    for (final entry in levels.entries) {
      if (entry.value != HeadlessAccessLevel.none) {
        filtered[entry.key] = entry.value;
      }
    }
    return HeadlessAuthGrant._(filtered, isAdmin);
  }

  /// Back-compat bridge: expand a coarse scope to a grant with identical reach.
  factory HeadlessAuthGrant.fromCoarse(ApiScope scope) => switch (scope) {
    ApiScope.admin => HeadlessAuthGrant.admin(),
    ApiScope.control => HeadlessAuthGrant._(
      _everyResourceAt(HeadlessAccessLevel.control),
      false,
    ),
    ApiScope.view => HeadlessAuthGrant._(
      _everyResourceAt(HeadlessAccessLevel.view),
      false,
    ),
    ApiScope.public => throw ArgumentError.value(
      scope,
      'scope',
      'no credential holds the public scope',
    ),
  };

  static Map<ApiResource, HeadlessAccessLevel> _everyResourceAt(
    HeadlessAccessLevel level,
  ) {
    return {for (final r in ApiResource.values) r: level};
  }

  HeadlessAccessLevel levelFor(ApiResource resource) {
    if (isAdmin) return HeadlessAccessLevel.control;
    return levels[resource] ?? HeadlessAccessLevel.none;
  }

  bool permits(RouteCapability capability) {
    if (capability.public) return true;
    if (capability.adminOnly) return isAdmin;
    return levelFor(capability.resource).index >= capability.level.index;
  }

  /// Best-effort coarse projection for the legacy `/api/info` scope list and
  /// the back-compat 403 fields. A fine-grained grant that mutates any resource
  /// reports as `control`; a read-only one as `view`.
  ApiScope get coarseScope {
    if (isAdmin) return ApiScope.admin;
    if (levels.values.contains(HeadlessAccessLevel.control)) {
      return ApiScope.control;
    }
    return ApiScope.view;
  }

  /// Canonical text form. Coarse grants round-trip to `admin`/`control`/`view`;
  /// fine-grained grants to a sorted `resource:level` comma list.
  String toSpec() {
    if (isAdmin) return 'admin';
    final entries = levels.entries.toList()
      ..sort((a, b) => a.key.index.compareTo(b.key.index));
    if (entries.isEmpty) return '';
    final everyControl =
        entries.length == ApiResource.values.length &&
        entries.every((e) => e.value == HeadlessAccessLevel.control);
    if (everyControl) return 'control';
    final everyView =
        entries.length == ApiResource.values.length &&
        entries.every((e) => e.value == HeadlessAccessLevel.view);
    if (everyView) return 'view';
    return entries.map((e) => '${e.key.wireName}:${e.value.name}').join(',');
  }

  /// Parse the canonical text form. Returns null on a malformed spec so the
  /// caller can fail closed. Accepts the coarse shortcuts (`view`, `control`,
  /// `admin`, plus the documented aliases) and the fine-grained
  /// `camera:control,mount:view` form.
  static HeadlessAuthGrant? parseSpec(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;

    final coarse = parseTokenScope(trimmed);
    if (coarse != null) return HeadlessAuthGrant.fromCoarse(coarse);

    final map = <ApiResource, HeadlessAccessLevel>{};
    for (final part in trimmed.split(',')) {
      final token = part.trim();
      if (token.isEmpty) continue;
      final kv = token.split(':');
      if (kv.length != 2) return null;
      final resource = ApiResource.tryParse(kv[0]);
      final level = parseHeadlessAccessLevel(kv[1]);
      if (resource == null || level == null) return null;
      map[resource] = level;
    }
    if (map.isEmpty) return null;
    return HeadlessAuthGrant.forResources(map);
  }
}

class HeadlessAuthPolicy {
  const HeadlessAuthPolicy._();

  /// The coarse scope [route] needs. A public route needs none; it reports
  /// `view` for the callers that compare scopes.
  static ApiScope requiredScopeFor(ApiRoute route) =>
      route.scope == ApiScope.public ? ApiScope.view : route.scope;

  static RouteCapability requiredCapabilityFor(ApiRoute route) =>
      switch (route.scope) {
        ApiScope.public => const RouteCapability.public(),
        ApiScope.view => RouteCapability(
          route.resource,
          HeadlessAccessLevel.view,
        ),
        ApiScope.control => RouteCapability(
          route.resource,
          HeadlessAccessLevel.control,
        ),
        ApiScope.admin => RouteCapability.admin(route.resource),
      };

  static bool permits({
    required HeadlessAuthGrant grant,
    required ApiRoute route,
  }) => grant.permits(requiredCapabilityFor(route));

  /// The 403 body for a grant that does not cover [route]. It names the
  /// resource and level so a fine-grained token's holder can see what is
  /// missing; the coarse scope fields are added only when the coarse scope is
  /// itself too low. Clients tell it from any other refusal by its code; the
  /// web pages read the named requirement.
  static Map<String, Object?> scopeDenialBody({
    required HeadlessAuthGrant grant,
    required ApiRoute route,
  }) {
    final capability = requiredCapabilityFor(route);
    final requiredScope = requiredScopeFor(route);
    final resourceName = capability.resource.wireName;
    final requiredLevelName = capability.adminOnly
        ? 'admin'
        : capability.level.name;
    final heldLevelName = grant.isAdmin
        ? 'admin'
        : grant.levelFor(capability.resource).name;
    return ApiErrorBody(
      code: ApiErrorBody.insufficientScope,
      message:
          'Token scope is not permitted for this endpoint: this credential '
          'holds $heldLevelName on $resourceName, and $requiredLevelName is '
          'required.',
      layout: ApiErrorLayout.codeAsError,
      details: {
        'requiredResource': resourceName,
        'requiredLevel': requiredLevelName,
        'tokenLevel': heldLevelName,
        if (grant.coarseScope.index < requiredScope.index) ...{
          'requiredScope': requiredScope.name,
          'tokenScope': grant.coarseScope.name,
        },
      },
    ).toJson();
  }
}
