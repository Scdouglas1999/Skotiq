import 'package:flutter/material.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// The name and description a saved template carries, as both "Save as
/// Template" dialogs (a whole sequence, or the selected steps) ask for them.
class TemplateDetailsFields extends StatelessWidget {
  const TemplateDetailsFields({
    super.key,
    required this.name,
    required this.description,
    this.enabled = true,
  });

  final TextEditingController name;
  final TextEditingController description;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SkotiqTextField(
            key: const ValueKey('template-name'),
            label: 'Name',
            hint: 'Template name',
            controller: name,
            enabled: enabled,
            autofocus: true,
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
          SkotiqTextField(
            key: const ValueKey('template-description'),
            label: 'Description',
            hint: 'What this template is for',
            controller: description,
            enabled: enabled,
            maxLines: 3,
            minLines: 2,
          ),
        ],
      );
}
