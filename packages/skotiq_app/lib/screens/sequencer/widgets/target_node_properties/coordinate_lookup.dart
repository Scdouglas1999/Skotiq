part of '../target_node_properties.dart';

/// One candidate returned by [targetCoordinateLookupProvider].
@immutable
class TargetCoordinateMatch {
  final String name;
  final String? catalogId;
  final double raHours;
  final double decDegrees;
  final String? objectType;

  /// `targets.id` when the match came from the local target library, so the
  /// editor can populate [TargetHeaderNode.catalogTargetId] and captured
  /// frames get attributed to the right row. `null` for installed-catalog
  /// matches, which have no library row behind them.
  final int? libraryTargetId;

  const TargetCoordinateMatch({
    required this.name,
    required this.raHours,
    required this.decDegrees,
    this.catalogId,
    this.objectType,
    this.libraryTargetId,
  });
}

/// Name → coordinates lookup for the Target editor and the co-imaging sheet,
/// run when the user asks for it.
///
/// Reads [targetResolverProvider]: the loaded catalog ranked by name, the
/// target library (the host's on a linked client) and the installed catalogs'
/// text search. Objects the name names outright come first, then the rest;
/// saved targets lead both. With no object named outright, SIMBAD is asked by
/// exact name; its answer leads the list. A source that fails does not hide
/// what the others found; the lookup fails only when nothing was found and a
/// source could not be read.
final targetCoordinateLookupProvider = FutureProvider.autoDispose
    .family<List<TargetCoordinateMatch>, String>((ref, query) async {
  final trimmed = query.trim();
  if (trimmed.length < 2) return const <TargetCoordinateMatch>[];

  final resolver = ref.read(targetResolverProvider);
  final sources = [
    ('Ranked-catalog', await resolver.ranked(trimmed, limit: 20)),
    ('Target-library', await resolver.library(trimmed)),
    ('Installed-catalog', await resolver.catalogSearch(trimmed)),
  ];
  Object? sourceFailure;
  StackTrace? sourceStackTrace;
  for (final (label, result) in sources) {
    if (result.error case final error?) {
      sourceFailure ??= error;
      sourceStackTrace ??= result.stackTrace;
      debugPrint('$label coordinate lookup failed: $error');
    }
  }
  // Saved targets lead each tier, so a library row keeps its id when the
  // catalogs know the same object.
  final local = [
    for (final (_, result) in sources)
      for (final m in result.matches)
        if (m.source == TargetMatchSource.library) m,
    for (final (_, result) in sources)
      for (final m in result.matches)
        if (m.source != TargetMatchSource.library) m,
  ];
  final ordered = [
    ...local.where((m) => m.exact),
    ...local.where((m) => !m.exact),
  ];

  if (!ordered.any((m) => m.exact)) {
    try {
      if (await resolver.online(trimmed) case final found?) {
        ordered.insert(0, found);
      }
    } on TargetNameLookupUnavailable catch (error, stackTrace) {
      sourceFailure ??= error;
      sourceStackTrace ??= stackTrace;
      debugPrint('SIMBAD coordinate lookup failed: ${error.message}');
    }
  }

  final matches = <TargetCoordinateMatch>[];
  final seen = <String>{};
  for (final match in ordered) {
    if (!seen.add(_lookupKey(match.catalogId ?? match.name))) continue;
    matches.add(TargetCoordinateMatch(
      name: match.name,
      catalogId: match.catalogId,
      raHours: match.raHours,
      decDegrees: match.decDegrees,
      objectType: match.objectType,
      libraryTargetId: match.libraryTargetId,
    ));
  }

  if (matches.isEmpty && sourceFailure != null) {
    Error.throwWithStackTrace(sourceFailure, sourceStackTrace!);
  }
  return matches;
});

String _lookupKey(String value) =>
    value.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');

/// Name-resolution affordance for the Target editor.
///
/// The section shows an explicit warning while the
/// coordinates are unset and offers a lookup by name
/// ([targetCoordinateLookupProvider]).
class _CoordinateLookupSection extends ConsumerStatefulWidget {
  final SkotiqColors colors;
  final TargetHeaderNode node;

  const _CoordinateLookupSection({required this.colors, required this.node});

  @override
  ConsumerState<_CoordinateLookupSection> createState() =>
      _CoordinateLookupSectionState();
}

class _CoordinateLookupSectionState
    extends ConsumerState<_CoordinateLookupSection> {
  /// The name that was searched, or null when no lookup has been run since the
  /// last apply. Kept separate from `node.targetName` so results don't churn
  /// while the user is still typing.
  String? _query;

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    final node = widget.node;
    final name = node.targetName.trim();
    final unset = node.coordinatesUnset;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (unset)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: SkotiqDecorations.tintedBadge(
                colors.warning,
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(LucideIcons.alertCircle,
                      size: 14, color: colors.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Coordinates not set: this target still points at the '
                      '0h/+0° default. Look them up or enter RA/Dec above.',
                      style: TextStyle(
                        fontSize: Responsive.fontSize(context, 12),
                        color: colors.warning,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        SizedBox(
          width: double.infinity,
          child: SkotiqButton(
            onPressed:
                name.length < 2 ? null : () => setState(() => _query = name),
            icon: LucideIcons.search,
            label: 'Look up coordinates',
            variant: unset ? ButtonVariant.primary : ButtonVariant.secondary,
            size: ButtonSize.small,
          ),
        ),
        if (_query != null) _buildResults(context, _query!),
      ],
    );
  }

  Widget _buildResults(BuildContext context, String query) {
    final colors = widget.colors;
    final lookup = ref.watch(targetCoordinateLookupProvider(query));

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: lookup.when(
        loading: () => _message(context, 'Searching for "$query"…'),
        error: (error, _) => _message(
          context,
          error is TargetNameLookupUnavailable
              ? '"$query" is not in your target library or installed '
                  'catalogs, and the SIMBAD lookup failed. ${error.message} '
                  'Install a catalog from Settings > Catalogs, or enter '
                  'RA/Dec above.'
              : 'Lookup failed. Enter RA/Dec manually.',
          isProblem: true,
        ),
        data: (matches) {
          if (matches.isEmpty) {
            return _message(
              context,
              'No match for "$query" in your target library, the '
              'installed catalogs or SIMBAD. Check the spelling, or enter '
              'RA/Dec above.',
              isProblem: true,
            );
          }
          return Container(
            constraints: const BoxConstraints(maxHeight: 190),
            decoration: BoxDecoration(
              color: colors.surfaceAlt,
              borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
              border: Border.all(color: colors.border),
            ),
            // The rows are ListTiles, which paint their ink on the nearest
            // Material ancestor; without this transparency layer the
            // surrounding decoration would swallow the splash (and Flutter
            // asserts about it in debug).
            child: Material(
              type: MaterialType.transparency,
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: matches.length,
                itemBuilder: (context, index) {
                  final match = matches[index];
                  return ListTile(
                    dense: true,
                    title: Text(
                      match.name,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: SkotiqTypography.fontSize13,
                      ),
                    ),
                    subtitle: Text(
                      '${_lookupRa(match.raHours)}  '
                      '${_lookupDec(match.decDegrees)}',
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: SkotiqTypography.fontSize11,
                      ),
                    ),
                    onTap: () => _apply(match),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _message(BuildContext context, String text, {bool isProblem = false}) {
    final colors = widget.colors;
    return Text(
      text,
      style: TextStyle(
        fontSize: Responsive.fontSize(context, 11),
        color: isProblem ? colors.warning : colors.textMuted,
      ),
    );
  }

  void _apply(TargetCoordinateMatch match) {
    ref.read(currentSequenceProvider.notifier).updateNode(
          widget.node.copyWith(
            targetName: match.name,
            raHours: match.raHours,
            decDegrees: match.decDegrees,
            catalogTargetId: match.libraryTargetId,
          ),
        );
    setState(() => _query = null);
  }
}

/// Format decimal RA hours as `HHh MMm SS.Ss` for the lookup result rows.
String _lookupRa(double hours) {
  var h = hours % 24;
  if (h < 0) h += 24;
  final hh = h.floor();
  final remMin = (h - hh) * 60;
  final mm = remMin.floor();
  final ss = (remMin - mm) * 60;
  return '${hh.toString().padLeft(2, '0')}h '
      '${mm.toString().padLeft(2, '0')}m '
      '${ss.toStringAsFixed(1).padLeft(4, '0')}s';
}

/// Format decimal declination degrees as `±DD° MM' SS"`.
String _lookupDec(double degrees) {
  final sign = degrees < 0 ? '-' : '+';
  final abs = degrees.abs();
  final dd = abs.floor();
  final remMin = (abs - dd) * 60;
  final mm = remMin.floor();
  final ss = (remMin - mm) * 60;
  return '$sign${dd.toString().padLeft(2, '0')}° '
      "${mm.toString().padLeft(2, '0')}' "
      '${ss.toStringAsFixed(0).padLeft(2, '0')}"';
}
