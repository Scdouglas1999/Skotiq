// ignore_for_file: invalid_use_of_protected_member

part of '../profile_editor_dialog.dart';

extension _ProfileEditorShellAndIdentity on _ProfileEditorDialogState {
  /// Persistent validation summary rendered INSIDE the dialog, above the
  /// sections.
  ///
  /// Replaces relying on a transient snackbar that appeared ~150 px below the
  /// Save button at the bottom edge of the window, dimmed by the modal barrier to
  /// a measured 2.00:1 contrast ratio, and disappeared after a few seconds. The
  /// banner stays until the form validates, sits where the user is already
  /// looking, and is not subject to the scrim.
  ///
  /// ONE banner (05 §11), never a stack: a single problem is stated as the
  /// banner's title, several are counted in the title and listed in its message.
  Widget _buildValidationBanner(SkotiqColors colors) {
    final messages = <String>[
      if (_nameError != null) _nameError!,
      ..._fieldErrors.values.whereType<String>(),
      ..._formErrors,
    ];
    if (messages.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceLg),
      child: SkotiqBanner(
        tone: BannerTone.error,
        title: messages.length == 1
            ? messages.single
            : 'Fix ${messages.length} problems before saving',
        message: messages.length == 1 ? null : messages.join(' • '),
      ),
    );
  }

  /// The dialog's footer: `[ghost Cancel] [primary Save]`, right-aligned with an
  /// 8px gap (05 §13). The chrome supplies the alignment and the gap; this only
  /// supplies the buttons, in reading order.
  List<Widget> _footerActions() {
    return [
      if (widget.mode == ProfileEditorMode.full)
        SkotiqButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(false),
          label: 'Cancel',
          variant: ButtonVariant.ghost,
        ),
      ListenableBuilder(
        listenable: _formListenable,
        builder: (context, _) => SkotiqButton(
          onPressed: _isSaving || !_hasUnsavedChanges ? null : _save,
          label: widget.profile == null ? 'Create profile' : 'Save changes',
          variant: ButtonVariant.primary,
          isLoading: _isSaving,
        ),
      ),
    ];
  }

  /// The embedded Profiles page's head: the profile's name, whether the form
  /// holds unsaved edits, and Save. It sits above the scrolling form and is as
  /// wide as the form, so Save stays beside what it saves.
  Widget _buildPageHead(SkotiqColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SkotiqTokens.space2xl,
        SkotiqTokens.spaceXl,
        SkotiqTokens.space2xl,
        0,
      ),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: profilePageMaxWidth),
          child: ListenableBuilder(
            listenable: _formListenable,
            builder: (context, _) {
              final name = _nameController.text.trim();
              return Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            name.isEmpty ? 'Unnamed profile' : name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SkotiqTypography.sectionTitle
                                .copyWith(color: colors.textPrimary),
                          ),
                        ),
                        const SizedBox(width: SkotiqTokens.spaceSm),
                        Text(
                          _hasUnsavedChanges ? 'Unsaved changes' : 'Saved',
                          style: SkotiqTypography.bodySm.copyWith(
                            color: _hasUnsavedChanges
                                ? colors.warning
                                : colors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: SkotiqTokens.spaceMd),
                  ..._footerActions(),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildIdentitySection(SkotiqColors colors, ThemeData theme) {
    return _SectionBlock(
      title: EquipmentProfilesRows.profileIdentity.title,
      icon: LucideIcons.user,
      isExpanded: _expandedSections['identity']!,
      onToggle: () => setState(() =>
          _expandedSections['identity'] = !_expandedSections['identity']!),
      summary: _nameController.text.isEmpty ? 'Unnamed' : _nameController.text,
      colors: colors,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _EditorRow(
            label: 'Profile name',
            child: SkotiqTextField(
              controller: _nameController,
              hint: 'e.g. Main imaging rig',
              errorText: _nameError,
              onChanged: (_) {
                // Clear a standing validation error the moment the user edits,
                // and refresh the section summary that mirrors the name.
                if (_nameError != null) {
                  setState(() => _nameError = null);
                } else {
                  setState(() {});
                }
              },
            ),
          ),
          const SizedBox(height: _rowGap),
          _EditorRow(
            label: 'Description',
            child: SkotiqTextField(
              controller: _descriptionController,
              hint: 'Optional, e.g. wide-field rig for the backyard',
            ),
          ),
          const SizedBox(height: _rowGap),
          _EditorRow(
            label: 'Icon',
            child: Wrap(
              spacing: SkotiqTokens.spaceSm,
              runSpacing: SkotiqTokens.spaceSm,
              children: _ProfileEditorDialogState._availableIcons.map((icon) {
                final isSelected = _selectedIcon == icon;
                return _IconOption(
                  icon: icon,
                  isSelected: isSelected,
                  onTap: () => setState(() => _selectedIcon = icon),
                  colors: colors,
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: _rowGap),
          _EditorRow(
            label: 'Accent color',
            child: Wrap(
              spacing: SkotiqTokens.spaceSm,
              runSpacing: SkotiqTokens.spaceSm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _ColorOption(
                  color: null,
                  isSelected: _selectedColor == null,
                  onTap: () => setState(() => _selectedColor = null),
                  colors: colors,
                ),
                ..._ProfileEditorDialogState._accentColors.map((accent) {
                  final (color, name) = accent;
                  final isSelected = _selectedColor == color;
                  return _ColorOption(
                    color: color,
                    name: name,
                    isSelected: isSelected,
                    onTap: () => setState(() => _selectedColor = color),
                    colors: colors,
                  );
                }),
              ],
            ),
          ),
          const SizedBox(height: _rowGap),
          _EditorSwitchRow(
            child: SkotiqSwitchRow(
              label: 'Default profile',
              subtitle: EquipmentProfilesRows.setAsActiveProfile.title,
              value: _isDefault,
              onChanged: (v) => setState(() {
                _isDefault = v;
                _isDefaultTouched = true;
              }),
            ),
          ),
        ],
      ),
    );
  }
}
