import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/database.dart' as db;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../harness/fixture.dart';
import '../../services/node_codec_goldens/node_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Written by `recovery_action_words_match_the_app` in executor/types.rs:
  // each action's serde tag, with the keys of its payload or null for a bare
  // word.
  final rust = (fixture('wire_words/recovery_actions.json')! as Map)
      .cast<String, Object?>();

  test(
    'every recovery action the app sends is one the sequencer reads',
    () async {
      final database = db.SkotiqDatabase.forTesting(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(database)],
      );
      addTearDown(() async {
        container.dispose();
        await database.close();
      });
      await container.read(appSettingsProvider.future);
      final serializer = container.read(
        Provider((ref) => SequenceSerializer(ref: ref, warn: (_) {})),
      );

      for (final action in RecoveryActionType.values) {
        final node = RecoveryNode(id: 'recovery', recoveryAction: action);
        final json =
            jsonDecode(
                  serializer.sequenceToJson(flatSequence('recovery', [node])),
                )
                as Map<String, dynamic>;
        final sent = (json['nodes'] as List)
            .cast<Map<String, dynamic>>()
            .singleWhere(
              (n) => n['id'] == 'recovery',
            )['node_type']['recovery_action'];
        switch (sent) {
          case final String word:
            expect(rust.containsKey(word), isTrue, reason: '$action as $word');
            expect(rust[word], isNull, reason: '$word is not a bare word');
          case final Map<String, dynamic> tagged:
            final MapEntry(key: tag, value: payload) = tagged.entries.single;
            expect(rust.containsKey(tag), isTrue, reason: '$action as $tag');
            expect(
              (payload as Map).keys.toList()..sort(),
              rust[tag],
              reason: '$tag payload',
            );
          default:
            fail('$action sent as $sent');
        }
      }
    },
  );
}
