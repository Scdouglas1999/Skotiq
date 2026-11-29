import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

import '../../harness/fixture.dart';

void main() {
  test('every state word the native executor sends has its state', () {
    // The file `state_words_match_the_app` in executor/types.rs reads.
    final words = (fixture('wire_words/native_run_states.json') as List)
        .cast<String>();
    expect(
      words.map(NativeRunState.parse).toList(),
      NativeRunState.values.where((s) => s != NativeRunState.unknown).toList(),
    );
  });

  test('in flight is the native executor\'s rule', () {
    // The file `in_flight_matches_the_app` in executor/types.rs writes.
    final native =
        (fixture('wire_words/native_run_states_in_flight.json')! as Map)
            .cast<String, bool>();
    expect({
      for (final word in native.keys)
        word: NativeRunState.parse(word).isInFlight,
    }, native);
  });

  test(
    'terminal, may-be-in-flight and in-flight answer as the callers need',
    () {
      String row(NativeRunState s) =>
          '${s.name} ${s.isTerminal} ${s.mayBeInFlight} ${s.isInFlight}';
      expect(NativeRunState.values.map(row).toList(), [
        'idle true false false',
        'running false true true',
        'paused false true true',
        'stopping false true true',
        'cancelled true false false',
        'completed true false false',
        'failed true false false',
        'recovering false true true',
        'unknown false true false',
      ]);
      expect(NativeRunState.parse('RUNNING'), NativeRunState.running);
      expect(NativeRunState.parse('finalizing'), NativeRunState.unknown);
    },
  );
}
