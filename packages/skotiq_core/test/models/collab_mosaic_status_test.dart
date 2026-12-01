import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

import '../harness/fixture.dart';

void main() {
  test('reads every status word the hub writes', () {
    final hubWords = (fixture('wire_words/collab_mosaic_status.json') as List)
        .cast<String>();
    expect([
      for (final status in CollabMosaicStatus.hubWords) status.wire,
    ], hubWords);
  });

  test('a stored word reads back as its status; any other word as none', () {
    for (final status in CollabMosaicStatus.values) {
      expect(CollabMosaicStatus.tryParse(status.wire), status);
    }
    expect(CollabMosaicStatus.tryParse('weird'), isNull);
    expect(CollabMosaicStatus.tryParse(null), isNull);
  });

  test('a hub mosaic with no or an unknown status reads as open', () {
    CollabMosaic decode(Object? status) => CollabMosaic.fromJson({
      'mosaicId': 'm',
      'ownerAccountId': 'o',
      'name': 'n',
      'rows': 1,
      'cols': 2,
      'status': status,
    });
    expect(decode(null).status, CollabMosaicStatus.open);
    expect(decode('weird').status, CollabMosaicStatus.open);
    expect(decode('assembling').isAssembling, isTrue);
    expect(decode('complete').isComplete, isTrue);
  });
}
