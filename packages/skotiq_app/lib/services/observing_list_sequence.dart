import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';

/// A sequence named [name] with one target header per list item, in list
/// order, under its root.
Sequence observingListSequence(String name, List<ObservingListItem> items) {
  final root = InstructionSetNode(name: 'Sequence');
  final headers = [
    for (var i = 0; i < items.length; i++)
      TargetHeaderNode(
        name: items[i].objectName,
        targetName: items[i].objectName,
        raHours: items[i].ra,
        decDegrees: items[i].dec,
        parentId: root.id,
        orderIndex: i,
      ),
  ];
  return Sequence.create(
    name: name,
    rootNodeId: root.id,
    nodes: {
      root.id: root.copyWith(childIds: [for (final h in headers) h.id]),
      for (final header in headers) header.id: header,
    },
  );
}
