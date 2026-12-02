// Shared installed-catalog card and status-chip presentation helpers.
part of '../catalog_settings_screen.dart';

mixin _CatalogCardBuilders on ConsumerState<CatalogSettingsScreen> {
  bool get _isDownloading;

  Future<void> _importCatalog(SkyCatalog catalog);

  String _formatDate(DateTime date);

  Widget _buildCatalogCard({
    required BuildContext context,
    required String title,
    required String description,
    required String sourceUrl,
    required CatalogStatus? status,
    required SkyCatalog catalog,
    required IconData icon,
    required String usedFor,
    String? latestVersion,
  }) {
    final colors = context.skotiqColors;
    final page = status == null ? null : CatalogPageStatus.thisMachine(status);
    final isInstalled = page != null && page.isInstalled;
    final needsRepair = page != null && page.needsRepair;
    // Only a version the app can fetch that is newer than the installed one
    // earns the badge.
    final updateAvailable = isInstalled &&
        latestVersion != null &&
        status?.version != null &&
        _isNewerCatalogVersion(status!.version!, latestVersion);

    return SkotiqPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: colors.textMuted, size: SkotiqTokens.iconMd),
              const SizedBox(width: SkotiqTokens.spaceMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SettingsSearchTarget(
                          title: title,
                          child: Text(
                            title,
                            style: SkotiqTypography.sectionTitle
                                .copyWith(color: colors.textPrimary),
                          ),
                        ),
                        if (page != null && (isInstalled || needsRepair))
                          _buildBadge(
                            context: context,
                            label: page.label,
                            color:
                                isInstalled ? colors.success : colors.warning,
                          ),
                        if (updateAvailable)
                          _buildBadge(
                            context: context,
                            label: 'Update available',
                            color: colors.warning,
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      description,
                      style: SkotiqTypography.bodySm.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              SkotiqIconButton(
                icon: SkotiqIcons.folderOpen,
                tooltip: 'Import from file',
                onPressed:
                    _isDownloading ? null : () => _importCatalog(catalog),
                size: IconButtonSize.sm,
                color: colors.textSecondary,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(SkotiqIcons.info,
                  size: 14, color: colors.textSecondary.withValues(alpha: 0.8)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  usedFor,
                  style: SkotiqTypography.caption.copyWith(
                    color: colors.textSecondary.withValues(alpha: 0.9),
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Source: $sourceUrl',
            style: SkotiqTypography.monoCaption.copyWith(
              color: colors.textSecondary.withValues(alpha: 0.7),
            ),
          ),
          if (needsRepair) _buildRepairNote(context, page),
          if (isInstalled && status != null) ...[
            const SizedBox(height: 12),
            Divider(color: colors.border),
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                _buildStatusChip(
                  context: context,
                  label: 'Objects',
                  value: _formatCount(status.objectCount),
                ),
                _buildStatusChip(
                  context: context,
                  label: 'Size',
                  value: _formatBytes(status.sizeBytes),
                ),
                if (status.version != null)
                  _buildStatusChip(
                    context: context,
                    label: 'Version',
                    value: status.version!,
                  ),
                if (_magnitudeDepth(catalog) != null)
                  _buildStatusChip(
                    context: context,
                    label: 'Depth',
                    value: _magnitudeDepth(catalog)!,
                  ),
                if (status.installedAt != null)
                  _buildStatusChip(
                    context: context,
                    label: 'Installed',
                    value: _formatDate(status.installedAt!),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// What is wrong with a catalog that needs repair, and how to repair it.
  Widget _buildRepairNote(BuildContext context, CatalogPageStatus page) {
    final colors = context.skotiqColors;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final error in page.errors)
            Text(
              error,
              style: SkotiqTypography.caption.copyWith(color: colors.error),
            ),
          Text(
            'Download it again or import it from a file to replace it.',
            style: SkotiqTypography.caption.copyWith(
              color: colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// Small rounded status/label badge (e.g. "Installed", "Update available").
  Widget _buildBadge({
    required BuildContext context,
    required String label,
    required Color color,
  }) {
    return SkotiqChip(
        label: label,
        tone: color == context.skotiqColors.success
            ? ChipTone.success
            : ChipTone.warning);
  }

  /// Human-readable magnitude depth for the installed catalog, or null when
  /// there is no honest depth to state.
  ///
  /// Stars quote [kHygFaintFloorMag], HYG's real completeness, the same number
  /// the Deep-Star card and the Layers panel quote.
  ///
  /// DSOs get no depth chip. OpenNGC is a compilation, not a magnitude-limited
  /// survey, so there is no magnitude it is complete to; the card's measured
  /// Objects count and file size already say what is installed.
  String? _magnitudeDepth(SkyCatalog catalog) => catalog == SkyCatalog.stars
      ? 'mag ≤ ${kHygFaintFloorMag.toStringAsFixed(1)}'
      : null;

  /// Whether [fetchable] names a catalog release genuinely NEWER than
  /// [installed] — the only case in which "Update available" is true.
  ///
  /// Catalog versions are dotted numeric strings, either a release number
  /// (`4.2`, `4.4`) or a year-month stamp (`2023.12`), so components are
  /// compared numerically and left to right; a shorter version is treated as
  /// zero-padded (`4` < `4.1`). Anything that does not parse as numbers falls
  /// back to "not newer": an unrecognized string is not evidence of an update,
  /// and the badge exists to send the user to a download that will actually
  /// give them something they do not have.
  static bool _isNewerCatalogVersion(String installed, String fetchable) {
    if (installed == fetchable) return false;
    final a = _versionComponents(installed);
    final b = _versionComponents(fetchable);
    if (a == null || b == null) return false;
    for (var i = 0; i < (a.length > b.length ? a.length : b.length); i++) {
      final lhs = i < a.length ? a[i] : 0;
      final rhs = i < b.length ? b[i] : 0;
      if (rhs > lhs) return true;
      if (rhs < lhs) return false;
    }
    return false;
  }

  /// `"2023.12"` -> `[2023, 12]`; null when any component is not an integer.
  static List<int>? _versionComponents(String version) {
    final trimmed = version.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split('.');
    final out = <int>[];
    for (final part in parts) {
      final value = int.tryParse(part);
      if (value == null) return null;
      out.add(value);
    }
    return out;
  }

  String _formatCount(int? count) =>
      count == null ? 'Unknown' : QuantityFormat.compactCount(count);

  String _formatBytes(int? bytes) =>
      bytes == null || bytes <= 0 ? 'Unknown' : ByteFormat.size(bytes);

  Widget _buildStatusChip({
    required BuildContext context,
    required String label,
    required String value,
  }) {
    return Readout(value: value, label: label, size: ReadoutSize.sm);
  }
}
