part of '../object_info_popup.dart';

class PopupInfoChip extends StatelessWidget {
  final String label;
  final String value;
  final SkotiqColors colors;

  const PopupInfoChip({
    super.key,
    required this.label,
    required this.value,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: ImageOverlayColors.foreground.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: SkotiqTypography.fontSize9,
              color: ImageOverlayColors.disabled,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: SkotiqTypography.labelQuiet
                .copyWith(color: ImageOverlayColors.secondary),
          ),
        ],
      ),
    );
  }
}

class PopupCoordRow extends StatelessWidget {
  final String label;
  final String value;
  final SkotiqColors colors;

  const PopupCoordRow({
    super.key,
    required this.label,
    required this.value,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          '$label: ',
          style: const TextStyle(
            fontSize: SkotiqTypography.fontSize11,
            color: ImageOverlayColors.disabled,
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(
              fontSize: SkotiqTypography.fontSize11,
              fontWeight: FontWeight.w500,
              color: ImageOverlayColors.secondary,
              fontFeatures: [ui.FontFeature.tabularFigures()],
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

class _AddToListDialog extends ConsumerStatefulWidget {
  final CelestialObject object;
  final CelestialCoordinate coordinates;

  const _AddToListDialog({
    required this.object,
    required this.coordinates,
  });

  @override
  ConsumerState<_AddToListDialog> createState() => _AddToListDialogState();
}

class _AddToListDialogState extends ConsumerState<_AddToListDialog> {
  final _newListNameController = TextEditingController();
  bool _creatingNew = false;

  @override
  void dispose() {
    _newListNameController.dispose();
    super.dispose();
  }

  String get _objectName {
    final obj = widget.object;
    if (obj is DeepSkyObject) {
      return getDsoDisplayInfo(obj).$1;
    }
    return obj.name;
  }

  String? get _catalogId {
    final obj = widget.object;
    if (obj is DeepSkyObject) {
      if (obj.isMessier && obj.messierNumber != null) return obj.messierNumber;
      if (obj.ngcIcDesignation != null) return obj.ngcIcDesignation;
      return obj.id;
    }
    return obj.id;
  }

  String? get _objectType {
    final obj = widget.object;
    if (obj is DeepSkyObject) return obj.type.displayName;
    if (obj is SolarSystemBody) return obj.kind.displayName;
    if (obj is Star) return 'Star';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final listsAsync = ref.watch(observingListsProvider);
    // With no list yet the name field shows straight away.
    final namingNewList =
        _creatingNew || (listsAsync.valueOrNull?.isEmpty ?? false);

    return AlertDialog(
      title: Text('Add "$_objectName" to List'),
      content: ConstrainedBox(
        constraints: AdaptiveDialogConstraints.hybrid(
          context,
          designMaxWidth: 300,
        ),
        child: listsAsync.when(
          data: (lists) {
            if (lists.isEmpty && !_creatingNew) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('No observing lists yet. Create one first.'),
                  const SizedBox(height: 16),
                  _buildNewListField(),
                ],
              );
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (lists.isNotEmpty) ...[
                  // A dialog measures its content, which a lazy list view
                  // cannot answer; the lists are few, so they are all built.
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.min(
                        200,
                        MediaQuery.sizeOf(context).height * 0.25,
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final list in lists)
                            ListTile(
                              dense: true,
                              leading: const Icon(SkotiqIcons.list, size: 18),
                              title: Text(list.name),
                              onTap: () => _addToList(list.id),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const Divider(),
                ],
                if (_creatingNew)
                  _buildNewListField()
                else
                  SkotiqButton(
                    label: 'Create new list',
                    icon: SkotiqIcons.add,
                    variant: ButtonVariant.ghost,
                    onPressed: () => setState(() => _creatingNew = true),
                  ),
              ],
            );
          },
          loading: () => const SizedBox(
            height: 80,
            child: Center(
                child: SkotiqMark(motion: SkotiqMarkMotion.loading, size: 36)),
          ),
          error: (e, _) => Text('Error loading lists: ${userFacingError(e)}'),
        ),
      ),
      actions: [
        SkotiqButton(
          label: 'Cancel',
          variant: ButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        if (namingNewList)
          SkotiqButton(
            label: 'Create & add',
            variant: ButtonVariant.primary,
            onPressed: _createAndAdd,
          ),
      ],
    );
  }

  Widget _buildNewListField() {
    return TextField(
      controller: _newListNameController,
      decoration: const InputDecoration(
        labelText: 'New list name',
        hintText: 'e.g., Winter Galaxies',
      ),
      autofocus: true,
      onSubmitted: (_) => _createAndAdd(),
    );
  }

  Future<void> _addToList(int listId) async {
    final notifier = ref.read(observingListNotifierProvider.notifier);
    final id = await notifier.addItem(
      listId: listId,
      objectName: _objectName,
      catalogId: _catalogId,
      objectType: _objectType,
      ra: widget.coordinates.ra,
      dec: widget.coordinates.dec,
      magnitude: widget.object.magnitude,
      sizeArcmin: widget.object is DeepSkyObject
          ? (widget.object as DeepSkyObject).sizeArcMin
          : null,
    );

    if (mounted) {
      Navigator.of(context).pop();
      final uiState = ref.read(observingListNotifierProvider);
      if (id != null) {
        context.showInfoSnackBar('Added $_objectName to list');
      } else if (uiState.errorMessage != null) {
        context.showErrorSnackBar(uiState.errorMessage!);
      } else if (uiState.statusMessage != null) {
        // No row written and no error: the benign "already in this list"
        // outcome. Say so instead of closing silently.
        context.showInfoSnackBar(uiState.statusMessage!);
      }
    }
  }

  Future<void> _createAndAdd() async {
    final name = _newListNameController.text.trim();
    if (name.isEmpty) return;

    final notifier = ref.read(observingListNotifierProvider.notifier);
    final listId = await notifier.createList(name: name);
    if (listId == null) {
      if (mounted) {
        final uiState = ref.read(observingListNotifierProvider);
        if (uiState.errorMessage != null) {
          context.showErrorSnackBar(uiState.errorMessage!);
        }
      }
      return;
    }

    await _addToList(listId);
  }
}
