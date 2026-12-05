import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../utils/snackbar_helper.dart';
import 'template_details_fields.dart';

/// A template category as the palette and the save dialog name it.
String snippetCategoryLabel(SnippetCategory category) => switch (category) {
      SnippetCategory.autofocus => 'Autofocus',
      SnippetCategory.dithering => 'Dithering',
      SnippetCategory.filterSequence => 'Filter Sequences',
      SnippetCategory.calibration => 'Calibration',
      SnippetCategory.safety => 'Safety',
      SnippetCategory.custom => 'Custom',
    };

/// The icons a saved template can carry.
const templateIconOptions = <(String, IconData)>[
  ('focus', LucideIcons.focus),
  ('palette', LucideIcons.palette),
  ('move', LucideIcons.move),
  ('shield', LucideIcons.shield),
  ('rotate-cw', LucideIcons.rotateCw),
  ('filter', LucideIcons.filter),
  ('camera', LucideIcons.camera),
  ('target', LucideIcons.target),
  ('clock', LucideIcons.clock),
  ('star', LucideIcons.star),
  ('zap', LucideIcons.zap),
  ('layers', LucideIcons.layers),
  ('repeat', LucideIcons.repeat),
  ('grid', LucideIcons.grid),
  ('puzzle', LucideIcons.puzzle),
];

/// "Save as Template" for the selected steps: the multi-selection when there
/// is one, else [node]. The tree row's menu and the template palette both
/// open this one dialog.
void showSaveSelectionAsTemplateDialog(
  BuildContext context,
  WidgetRef ref,
  SequenceNode node,
) {
  final sequence = ref.read(currentSequenceProvider);
  if (sequence == null) return;
  showDialog<void>(
    context: context,
    builder: (_) => _SaveSelectionAsTemplateDialog(
      parentContext: context,
      ref: ref,
      node: node,
      sequence: sequence,
    ),
  );
}

class _SaveSelectionAsTemplateDialog extends StatefulWidget {
  const _SaveSelectionAsTemplateDialog({
    required this.parentContext,
    required this.ref,
    required this.node,
    required this.sequence,
  });

  final BuildContext parentContext;
  final WidgetRef ref;
  final SequenceNode node;
  final Sequence sequence;

  @override
  State<_SaveSelectionAsTemplateDialog> createState() =>
      _SaveSelectionAsTemplateDialogState();
}

class _SaveSelectionAsTemplateDialogState
    extends State<_SaveSelectionAsTemplateDialog> {
  late final _name = TextEditingController(text: widget.node.name);
  final _description = TextEditingController();
  SnippetCategory _category = SnippetCategory.custom;
  late String _iconName =
      templateIconOptions.any((option) => option.$1 == widget.node.iconName)
          ? widget.node.iconName
          : 'puzzle';

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save(BuildContext dialogContext) async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      widget.parentContext.showErrorSnackBar('Please enter a template name');
      return;
    }
    final description = _description.text.trim();
    final messenger = ScaffoldMessenger.of(widget.parentContext);
    // The whole multi-selection when there is one, else this step;
    // createSnippetFromSelection refuses steps that do not share a parent.
    final multi = widget.ref.read(multiSelectedNodeIdsProvider);
    final nodeIds = multi.isNotEmpty ? multi.toList() : [widget.node.id];
    Navigator.of(dialogContext).pop();
    try {
      final snippet = createSnippetFromSelection(
        name: name,
        description: description.isEmpty ? 'Custom template' : description,
        category: _category,
        iconName: _iconName,
        nodeIds: nodeIds,
        sequence: widget.sequence,
      );
      await widget.ref
          .read(customSnippetsProvider.notifier)
          .addSnippet(snippet);
      messenger.showSuccessSnackBar('Template "$name" created successfully');
    } catch (e) {
      messenger.showErrorSnackBar(
        'Failed to create template: ${userFacingError(e)}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    Widget label(String text) => Padding(
          padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceSm),
          child: Text(
            text,
            style: SkotiqTypography.labelSm.copyWith(
              color: colors.textSecondary,
            ),
          ),
        );
    return AlertDialog(
      backgroundColor: colors.surfaceOverlay,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
      ),
      title: Row(
        children: [
          Icon(LucideIcons.bookmark, size: 20, color: colors.primary),
          const SizedBox(width: SkotiqTokens.spaceMd),
          Text(
            'Save as template',
            style: SkotiqTypography.sectionTitle.copyWith(
              color: colors.textPrimary,
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: AdaptiveDialogConstraints.hybrid(
          context,
          designMaxWidth: 400,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TemplateDetailsFields(name: _name, description: _description),
              const SizedBox(height: SkotiqTokens.spaceLg),
              label('Category'),
              SkotiqDropdown.of<SnippetCategory>(
                value: _category,
                options: SnippetCategory.values,
                labelOf: snippetCategoryLabel,
                onChanged: (value) => setState(() => _category = value),
              ),
              const SizedBox(height: SkotiqTokens.spaceLg),
              label('Icon'),
              _IconPicker(
                selected: _iconName,
                onSelected: (name) => setState(() => _iconName = name),
              ),
            ],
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
          onPressed: () => _save(context),
          label: 'Save',
          variant: ButtonVariant.primary,
          size: ButtonSize.small,
        ),
      ],
    );
  }
}

class _IconPicker extends StatelessWidget {
  const _IconPicker({required this.selected, required this.onSelected});

  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final shape = BorderRadius.circular(SkotiqTokens.radiusLg);
    return Wrap(
      spacing: SkotiqTokens.spaceSm,
      runSpacing: SkotiqTokens.spaceSm,
      children: [
        for (final (name, icon) in templateIconOptions)
          Semantics(
            button: true,
            enabled: true,
            selected: name == selected,
            label: '$name icon',
            child: InkWell(
              onTap: () => onSelected(name),
              borderRadius: shape,
              child: Container(
                width: 40,
                height: 40,
                decoration: name == selected
                    ? SkotiqDecorations.selectedSurface(
                        colors.primary,
                        borderRadius: shape,
                        fillAlpha: 0.2,
                      )
                    : BoxDecoration(
                        color: colors.surfaceAlt,
                        borderRadius: shape,
                        border: Border.all(color: colors.border),
                      ),
                child: Icon(
                  icon,
                  size: 18,
                  color:
                      name == selected ? colors.primary : colors.textSecondary,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
