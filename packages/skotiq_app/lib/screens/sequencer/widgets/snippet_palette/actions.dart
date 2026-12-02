part of '../snippet_palette.dart';

extension _SnippetPaletteActions on _SnippetPaletteState {
  void _showCreateSnippetDialog() {
    final selectedNodeId = ref.read(selectedNodeIdProvider);
    final node = ref.read(currentSequenceProvider)?.nodes[selectedNodeId];
    if (node == null) return;
    showSaveSelectionAsTemplateDialog(context, ref, node);
  }

  Future<void> _handleDeleteSnippet(TemplateSnippet snippet) async {
    if (snippet.isBuiltIn) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: widget.colors.surfaceOverlay,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
        ),
        title: Row(
          children: [
            Icon(
              LucideIcons.trash2,
              size: 20,
              color: widget.colors.error,
            ),
            const SizedBox(width: 12),
            Text(
              'Delete template',
              style: TextStyle(
                fontSize: SkotiqTypography.fontSize18,
                fontWeight: FontWeight.w600,
                color: widget.colors.textPrimary,
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: AdaptiveDialogConstraints.hybrid(
            context,
            designMaxWidth: 400,
          ),
          child: Text(
            'Are you sure you want to delete "${snippet.name}"? This action cannot be undone.',
            style: TextStyle(
              fontSize: SkotiqTypography.fontSize14,
              color: widget.colors.textSecondary,
            ),
          ),
        ),
        actions: [
          SkotiqButton(
            onPressed: () => Navigator.of(context).pop(),
            label: 'Cancel',
            variant: ButtonVariant.ghost,
            size: ButtonSize.small,
          ),
          SkotiqButton(
            onPressed: () => Navigator.of(context).pop(true),
            label: 'Delete',
            variant: ButtonVariant.destructive,
            size: ButtonSize.small,
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await ref.read(customSnippetsProvider.notifier).removeSnippet(snippet.id);
      if (!mounted) return;
      context.showInfoSnackBar('Template "${snippet.name}" deleted');
    } catch (e) {
      if (!mounted) return;
      context.showErrorSnackBar(
        'Failed to delete template: ${userFacingError(e)}',
      );
    }
  }

  Future<void> _handleImportSnippet() async {
    if (!_beginSnippetFileAction()) return;
    try {
      final service = ref.read(snippetFileServiceProvider);
      final imported = await service.importSnippet();
      if (imported == null) return; // user canceled

      await ref.read(customSnippetsProvider.notifier).addSnippet(imported);

      if (!mounted) return;
      context.showSuccessSnackBar('Imported snippet "${imported.name}"');
    } on SnippetVersionMismatchException catch (e) {
      // Loud, distinct path so the user understands an upgrade — not a
      // file fix — is required. Different copy from the schema-issue
      // branch below.
      if (!mounted) return;
      _showImportErrorDialog(
        title: 'Snippet from a newer Skotiq',
        body:
            'The selected snippet was authored with schema version ${e.fileVersion}, '
            'but this build of Skotiq only supports up to version '
            '${e.supportedVersion}. Update Skotiq and try again.',
      );
    } on SnippetImportException catch (e) {
      if (!mounted) return;
      _showImportErrorDialog(
        title: 'Snippet file is invalid',
        body: 'The snippet file could not be imported. Fix the following issue'
            '${e.issues.length == 1 ? '' : 's'} and try again:',
        issues: e.issues,
      );
    } catch (e) {
      if (!mounted) return;
      context.showErrorSnackBar(
        'Failed to import snippet: ${userFacingError(e)}',
      );
    } finally {
      _finishSnippetFileAction();
    }
  }

  Future<void> _handleExportSnippet(TemplateSnippet snippet) async {
    if (!_beginSnippetFileAction()) return;
    try {
      final service = ref.read(snippetFileServiceProvider);
      final savedPath = await service.exportSnippet(snippet);
      if (savedPath == null) return; // user canceled

      if (!mounted) return;
      // `_handleShareSnippet` routes touch platforms to the share sheet, but
      // this method is still directly invocable there — and on a phone the
      // export now lands in the app sandbox, so naming the basename would
      // describe a file the user cannot open. Reveal handles both: share sheet
      // on touch, the same success line on desktop.
      await revealExportedFile(
        context,
        savedPath,
        subject: 'Skotiq snippet: ${snippet.name}',
        desktopMessage:
            'Exported "${snippet.name}" to ${p.basename(savedPath)}',
      );
    } catch (e) {
      if (!mounted) return;
      context.showErrorSnackBar(
        'Failed to export snippet: ${userFacingError(e)}',
      );
    } finally {
      _finishSnippetFileAction();
    }
  }

  /// Share via the platform share sheet (iOS / Android / macOS). On
  /// platforms without a share sheet this falls back to
  /// [_handleExportSnippet] — the user gets a save dialog instead and
  /// can attach the resulting file to whatever they like.
  Future<void> _handleShareSnippet(TemplateSnippet snippet) async {
    if (!platformHasShareSheet()) {
      // Desktop fallback: open the export dialog. Same user-visible
      // result (a file they can attach to anything) without pretending
      // we can drive a system share UI that doesn't exist.
      await _handleExportSnippet(snippet);
      return;
    }

    if (!_beginSnippetFileAction()) return;
    try {
      final service = ref.read(snippetFileServiceProvider);

      // Stage the bundle in the OS temp directory under a filename the
      // share sheet preview can show. Cleanup of temp dirs is handled
      // by the OS — share_plus copies the file before returning, so a
      // later sweep won't break the share itself.
      final tmpDir = await getTemporaryDirectory();
      final filename = service.suggestedFilename(snippet);
      final tmpPath = p.join(tmpDir.path, filename);
      await service.exportSnippetToPath(snippet, tmpPath);

      await Share.shareXFiles(
        [XFile(tmpPath, mimeType: 'application/json')],
        subject: snippet.name,
        text: 'Skotiq snippet: ${snippet.name}\n\n${snippet.description}',
      );
    } catch (e) {
      if (!mounted) return;
      context.showErrorSnackBar(
        'Failed to share snippet: ${userFacingError(e)}',
      );
    } finally {
      _finishSnippetFileAction();
    }
  }

  void _showImportErrorDialog({
    required String title,
    required String body,
    List<SnippetImportIssue> issues = const [],
  }) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.colors.surfaceOverlay,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
        ),
        title: Row(
          children: [
            Icon(
              LucideIcons.alertTriangle,
              size: 20,
              color: widget.colors.error,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: SkotiqTypography.fontSize18,
                  fontWeight: FontWeight.w600,
                  color: widget.colors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: AdaptiveDialogConstraints.hybrid(
            ctx,
            designMaxWidth: 480,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                body,
                style: TextStyle(
                  fontSize: SkotiqTypography.fontSize13,
                  color: widget.colors.textSecondary,
                ),
              ),
              if (issues.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  constraints: const BoxConstraints(maxHeight: 280),
                  decoration: BoxDecoration(
                    color: widget.colors.surfaceAlt,
                    border: Border.all(color: widget.colors.border),
                    borderRadius: BorderRadius.circular(SkotiqTokens.radiusMd),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: issues
                          .map(
                            (i) => Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(
                                i.field.isEmpty
                                    ? '• ${i.message}'
                                    : '• ${i.field}: ${i.message}',
                                style: TextStyle(
                                  fontSize: SkotiqTypography.fontSize12,
                                  color: widget.colors.textPrimary,
                                  fontFamily: SkotiqTypography.fontFamilyMono,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          SkotiqButton(
            onPressed: () => Navigator.of(ctx).pop(),
            label: 'Close',
            variant: ButtonVariant.primary,
            size: ButtonSize.small,
          ),
        ],
      ),
    );
  }
}
