import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  test('a carried step is included unless a note other than an omission '
      'already explains it', () {
    const notes = [
      RecipeDraftNote(
        opId: 'stretch',
        outcome: 'omitted',
        reason: 'skipped at the first measure',
      ),
      RecipeDraftNote(
        opId: 'background_extract',
        outcome: 'remeasured',
        reason: 'measured again',
      ),
    ];

    final account = draftAccountWithIncluded([
      'background_extract',
      'stretch',
      'color_calibration',
    ], notes);

    expect(account.map((n) => '${n.opId}:${n.outcome}'), [
      'stretch:omitted',
      'background_extract:remeasured',
      'stretch:included',
      'color_calibration:included',
    ]);
  });
}
