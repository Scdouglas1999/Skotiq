// A sequence document saved by an earlier build (the stored golden, one node
// of every type with every field set) reads back and writes out unchanged:
// node type names and field names stay as saved.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a saved sequence document reads and writes back as saved', () {
    final saved =
        jsonDecode(
              File(
                'test/services/node_codec_goldens/goldens/file_sequence_document.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final files = SequenceFileService();
    final sequence = files.parseFromMap(saved);
    expect(sequence.nodes, isNotEmpty);
    for (final node in sequence.nodes.values) {
      expect(NodeKind.forDocumentName(node.nodeType), same(node.kind));
    }
    expect(
      jsonDecode(jsonEncode(files.sequenceToMap(sequence))),
      jsonDecode(jsonEncode(saved)),
    );
  });
}
