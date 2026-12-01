// The adaptive-swap answer the host writes is the one the network backend
// reads, through JSON text as it crosses the link.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

Map<String, dynamic> _overTheLink(Map<String, Object?> body) =>
    jsonDecode(jsonEncode(body)) as Map<String, dynamic>;

void main() {
  test('a running adaptive swap reads back as the same snapshot', () {
    final snapshot = AdaptiveSwapSnapshot(
      score: ConditionsScore(
        score: 72,
        transparencyScore: 80,
        seeingScore: 70,
        cloudScore: 75,
        windScore: 55,
        generatedAt: DateTime.utc(2026, 11, 30, 23, 15),
      ),
      state: const AdaptiveSwapRuntimeState(currentTargetId: 'm31'),
    );
    expect(
      adaptiveSwapFromWire(_overTheLink(adaptiveSwapAnswer(snapshot))),
      snapshot,
    );
  });

  test('no adaptive swap reads back as none', () {
    final body = _overTheLink(adaptiveSwapAnswer(null));
    expect(body, {'adaptiveSwap': null});
    expect(adaptiveSwapFromWire(body), isNull);
  });

  test('an answer whose snapshot is not an object is refused', () {
    expect(
      () => adaptiveSwapFromWire({'adaptiveSwap': '{"state":{}}'}),
      throwsFormatException,
    );
  });
}
