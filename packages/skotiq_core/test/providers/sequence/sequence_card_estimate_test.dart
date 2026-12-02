import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/src/providers/sequence/sequencer_defaults.dart';
import 'package:skotiq_core/src/providers/sequence_repository_provider.dart';

import '../../harness/in_memory_database.dart';

void main() {
  test("a saved plan's library card is timed with the operator's overheads, "
      'as the Builder is', () async {
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        sequencerOverheadConfigProvider.overrideWithValue(
          const SequenceOverheadConfig(downloadOverheadPerExposureSecs: 600),
        ),
      ],
    );
    addTearDown(container.dispose);
    final light = ExposureNode(
      id: 'light',
      parentId: 'root',
      durationSecs: 60,
      count: 1,
    );
    final root = InstructionSetNode(id: 'root', childIds: [light.id]);
    final sequence = Sequence.create(
      name: 'One light',
      rootNodeId: root.id,
      nodes: {root.id: root, light.id: light},
    );

    final repository = container.read(sequenceRepositoryProvider);
    await repository.saveSequence(sequence);
    final summary = (await repository.loadSequenceSummaries()).single;

    // 60 s of light and the operator's 600 s download: 11 minutes.
    expect(summary.totalIntegrationSecs, 11 * 60);
  });
}
